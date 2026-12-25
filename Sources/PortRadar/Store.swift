import AppKit
import PortRadarCore
import SwiftUI

@MainActor
final class Store: ObservableObject {
    static let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PortRadar")
    static let logs = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/PortRadar")

    @Published private(set) var sites: [Site] = []
    @Published private(set) var others: [OtherPort] = []
    @Published private(set) var brokenCount = 0
    var onChange: () -> Void = {}

    /// A broken site comes back even if it was hidden.
    var visible: [Site] { sites.filter { !$0.hidden || $0.isBroken } }
    var runningCount: Int { sites.filter(\.isRunning).count }

    private struct Saved: Codable {
        var root: String, port: Int, name: String, branch: String?, command: SavedCommand?, hidden: Bool, lastSeen: Date, previewPath: String?
    }
    private var file: URL { Self.support.appendingPathComponent("sites.json") }
    private var lastSaved = Data()
    private var awake: NSObjectProtocol?
    private let session: URLSession = {
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 20
        settings.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: settings, delegate: StayLocal(), delegateQueue: nil)
    }()

    func run() {
        // Without this, App Nap slows the scan to a crawl whenever windows cover the board.
        awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Watching local servers")
        restore()
        Task {
            while !Task.isCancelled {
                let result = await Task.detached(priority: .utility) { Servers.classify(ProcessTable.scan()) }.value
                apply(result.servers.filter(Debug.includes), others: result.others)
                takeShots()
                Debug.tick(self)
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    // MARK: Scanning

    private func apply(_ servers: [DevServer], others: [OtherPort]) {
        let live = Dictionary(uniqueKeysWithValues: servers.map { ($0.id, $0) })
        var list = sites
        for server in servers where !list.contains(where: { $0.id == server.id }) {
            list.append(Site(id: server.id, root: server.project.root, port: server.port, name: server.project.name, branch: server.project.branch))
        }
        for site in list {
            if let server = live[site.id] { update(site, with: server) } else { markGone(site) }
            let holder = servers.first { $0.port == site.port && $0.id != site.id }?.project.name ?? others.first { $0.port == site.port }?.name
            if site.portHolder != holder { site.portHolder = holder }
        }
        // A server that ended by itself and cannot be started again leaves nothing useful behind.
        list.removeAll { !$0.isRunning && $0.command == nil && $0.state == .stopped }
        list.sort { ($0.port, $0.root) < ($1.port, $1.root) }
        if list.map(\.id) != sites.map(\.id) { sites = list }
        if self.others != others { self.others = others }
        changed()
        save()
    }

    private func update(_ site: Site, with server: DevServer) {
        let isNew = site.server?.listener.started != server.listener.started || site.server?.listener.pid != server.listener.pid
        site.server = server
        site.lastSeen = Date()
        if site.memory != server.memory { site.memory = server.memory }
        if site.name != server.project.name { site.name = server.project.name }
        if site.branch != server.project.branch { site.branch = server.project.branch }
        if isNew {
            site.command = SavedCommand(server) ?? site.command
            site.reset()
            site.failedProbes = 0
            site.nextProbe = .distantPast
            site.set(.starting)
            site.watcher = FolderWatcher(folder: Project.watchRoot(site.root)) { [weak self, weak site] in
                MainActor.assumeIsolated {
                    guard let self, let site, site.image != nil || site.overlayError != nil || site.httpError != nil else { return }
                    site.needsShot = true
                    self.takeShots()
                }
            }
        }
        // While broken, look again now and then: some fixes, like starting a database, change no file.
        if site.isBroken, site.image != nil || site.overlayError != nil, Date().timeIntervalSince(site.lastShot) > 10 { site.needsShot = true }
        if site.state != .stopping, !site.probing, site.nextProbe <= Date() { probe(site) }
    }

    private func markGone(_ site: Site) {
        if site.server != nil {
            site.server = nil
            site.memory = 0
            site.reset()
            site.set(.stopped)
        } else if site.state == .starting, Date().timeIntervalSince(site.stateSince) > 45 {
            site.set(.failedToStart)
        }
    }

    // MARK: Health

    /// Asks for the home page. Rarely while healthy, so dev-server logs stay readable.
    private func probe(_ site: Site) {
        site.probing = true
        let server = site.server?.listener
        Task {
            defer { site.probing = false }
            let began = Date()
            var request = URLRequest(url: site.url)
            request.setValue("text/html,application/json;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
            do {
                let (data, response) = try await session.data(for: request)
                guard site.server?.listener == nil || site.server?.listener.pid == server?.pid, site.isRunning else { return }
                let http = response as? HTTPURLResponse
                let status = http?.statusCode ?? 0
                site.failedProbes = 0
                site.latency = max(1, Int(Date().timeIntervalSince(began) * 1000))
                let wasBroken = site.httpError != nil
                site.httpError = status >= 500 ? SiteError(title: "Error \(status)", message: "The page fails to load.") : nil
                if http?.mimeType == "text/html" {
                    if (site.image == nil && site.overlayError == nil) || wasBroken != (site.httpError != nil) { site.needsShot = true; takeShots() }
                } else if (300..<400).contains(status) {
                    site.responseText = "This page redirects to\n" + (URL(string: http?.value(forHTTPHeaderField: "Location") ?? "")?.host() ?? "another site")
                } else if site.image == nil {
                    let text = String(decoding: data.prefix(600), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    site.responseText = "GET / \(status)\n" + (text.isEmpty ? "Empty response" : text)
                }
                site.nextProbe = Date().addingTimeInterval(site.httpError == nil ? 30 : 4)
            } catch {
                guard site.isRunning else { return }
                let code = (error as? URLError)?.code
                if code == .timedOut || code == .cannotConnectToHost {
                    site.failedProbes += 1
                } else {
                    // Listening, but not speaking HTTP. That is healthy, just not a page.
                    site.failedProbes = 0
                    site.latency = site.latency ?? 0
                    site.responseText = "No web page on this port"
                }
                site.nextProbe = Date().addingTimeInterval(4)
            }
            site.refreshHealth()
            changed()
        }
    }

    // MARK: Previews

    private let camera = PageCamera()
    private var shooting = false
    private(set) var shotCount = 0
    var boardIsVisible: () -> Bool = { true }

    /// At most one page at a time, and each site only every few seconds however fast files change.
    private var pause: TimeInterval { ProcessInfo.processInfo.isLowPowerModeEnabled ? 15 : boardIsVisible() ? 2 : 5 }

    func takeShots() {
        guard !shooting else { return }
        let due = sites.filter { $0.needsShot && $0.isRunning && $0.state != .stopping && Date().timeIntervalSince($0.lastShot) >= pause }
        guard let site = due.min(by: { $0.lastShot < $1.lastShot }), let server = site.server?.listener else { return }
        shooting = true
        site.needsShot = false   // a change during the shot asks for another
        Task {
            let shot = await camera.shoot(site.url)
            shooting = false
            shotCount += 1
            site.lastShot = Date()
            if site.server?.listener.pid == server.pid, site.server?.listener.started == server.started, let shot {
                Debug.record(shot.overlay)
                site.overlayError = shot.overlay.map { .parse(title: $0["title"] ?? "Build failed", message: $0["message"] ?? "", file: $0["file"] ?? "", root: site.root) }
                if let status = shot.status {
                    site.httpError = status >= 500 ? SiteError(title: "Error \(status)", message: "The page fails to load.") : nil
                }
                if let image = shot.image, !site.isBroken || site.overlayError == nil { site.image = image }
                site.refreshHealth()
                changed()
            }
            takeShots()
        }
    }

    func refreshPreview(_ site: Site) { site.needsShot = true; site.lastShot = .distantPast; takeShots() }

    func setPreviewPath(_ path: String, for site: Site) {
        let clean = "/" + path.trimmingCharacters(in: .whitespaces).drop { $0 == "/" }
        guard URL(string: "http://localhost:\(site.port)\(clean)") != nil else { return }
        site.previewPath = clean
        site.nextProbe = .distantPast
        refreshPreview(site)
        save()
    }

    // MARK: Actions

    func open(_ site: Site) { NSWorkspace.shared.open(site.url) }

    func openError(_ site: Site) {
        guard case .broken(let error) = site.state, let file = error.file else { return open(site) }
        Editor.open(URL(fileURLWithPath: site.root).appendingPathComponent(file), line: error.line)
    }

    func stop(_ site: Site, force: Bool = false) {
        guard let server = site.server else { return }
        site.command = SavedCommand(server) ?? site.command
        site.set(.stopping)
        changed()
        Task {
            // Rescan first, so workers started since the last scan are included.
            let fresh = await Task.detached { Servers.classify(ProcessTable.scan()).servers.first { $0.id == server.id } }.value
            let result = await Control.stop((fresh ?? server).members, force: force)
            if result == .stopped { markGone(site) } else { site.set(.refusedToStop) }
            changed()
            save()
        }
    }

    func keep(_ site: Site) { site.set(.starting); site.nextProbe = .distantPast }

    func start(_ site: Site) {
        guard !site.isRunning, let command = site.command, site.portHolder == nil else { return }
        site.set(.starting)
        do { try Control.start(command, log: site.log) } catch { site.set(.failedToStart) }
        changed()
    }

    func toggleHidden(_ site: Site) { site.hidden.toggle(); objectWillChange.send(); changed(); save() }

    func forget(_ site: Site) {
        guard !site.isRunning else { return }
        sites.removeAll { $0.id == site.id }
        changed()
        save()
    }

    func changed() {
        let broken = sites.filter(\.isBroken).count
        if broken != brokenCount { brokenCount = broken }
        onChange()
    }

    // MARK: Saving

    private func restore() {
        guard !Debug.isFiltering, let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([Saved].self, from: data) else { return }
        sites = saved.filter { $0.lastSeen > Date().addingTimeInterval(-7 * 86400) && FileManager.default.fileExists(atPath: $0.root) }.map {
            let site = Site(id: DevServer.id(root: $0.root, port: $0.port), root: $0.root, port: $0.port, name: $0.name, branch: $0.branch, previewPath: $0.previewPath ?? "/")
            site.command = $0.command; site.hidden = $0.hidden; site.lastSeen = $0.lastSeen
            site.set(.stopped)
            return site
        }
    }

    private func save() {
        guard !Debug.isFiltering else { return }
        // Round to the hour, so an idle app does not rewrite the file every two seconds.
        let saved = sites.map { Saved(root: $0.root, port: $0.port, name: $0.name, branch: $0.branch, command: $0.command, hidden: $0.hidden,
                                      lastSeen: Date(timeIntervalSinceReferenceDate: ($0.lastSeen.timeIntervalSinceReferenceDate / 3600).rounded(.up) * 3600),
                                      previewPath: $0.previewPath) }
        guard let data = try? JSONEncoder().encode(saved), data != lastSaved else { return }
        lastSaved = data
        try? FileManager.default.createDirectory(at: Self.support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

/// Health checks stay on this Mac even if a page redirects elsewhere.
private final class StayLocal: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        ["localhost", "127.0.0.1", "::1"].contains(request.url?.host() ?? "") ? request : nil
    }
}

@MainActor
enum Editor {
    static func open(_ file: URL, line: Int?) {
        for scheme in ["cursor", "vscode", "windsurf", "zed"] {
            guard let probe = URL(string: "\(scheme)://file/"), NSWorkspace.shared.urlForApplication(toOpen: probe) != nil,
                  let path = file.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                  let url = URL(string: "\(scheme)://file\(path)" + (line.map { ":\($0)" } ?? "")) else { continue }
            NSWorkspace.shared.open(url)
            return
        }
        NSWorkspace.shared.open(file)
    }
}
