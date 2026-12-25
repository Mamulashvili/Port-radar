import AppKit
import PortRadarCore
import SwiftUI

enum SiteState: Equatable {
    case starting, up, broken(SiteError), notAnswering, stopping, refusedToStop, stopped, failedToStart
}

/// One card. It outlives its server so a stopped project can be started again.
@MainActor
final class Site: ObservableObject, Identifiable {
    let id: String
    let root: String
    let port: Int
    @Published var name: String
    @Published var branch: String?
    @Published var state: SiteState = .starting
    @Published var stateSince = Date()
    @Published var memory: UInt64 = 0
    @Published var latency: Int?
    @Published var responseText: String?
    @Published var image: NSImage?
    @Published var previewPath: String
    @Published var hidden = false
    @Published var portHolder: String?
    /// Why the last start did not work, when that is known.
    var startProblem: String?
    var server: DevServer?
    var command: SavedCommand?
    var lastSeen = Date()
    var failedProbes = 0
    var nextProbe = Date.distantPast
    var probing = false
    var needsShot = false
    var lastShot = Date.distantPast
    var changedAt = Date.distantPast
    var lookAgain: Date?
    var failedShots = 0
    var watcher: FolderWatcher?
    var overlayError: SiteError?
    var httpError: SiteError?

    init(id: String, root: String, port: Int, name: String, branch: String?, previewPath: String = "/") {
        self.previewPath = previewPath
        self.id = id; self.root = root; self.port = port; self.name = name; self.branch = branch
    }

    var url: URL { URL(string: "http://localhost:\(port)\(previewPath)") ?? URL(string: "http://localhost:\(port)/")! }
    var log: URL { Store.logs.appendingPathComponent("\(name.replacingOccurrences(of: "/", with: "-"))-\(port).log") }
    var isBroken: Bool {
        switch state { case .broken, .notAnswering, .failedToStart: true; default: false }
    }
    var isRunning: Bool { server != nil }
    var container: ContainerRef? { server?.container?.ref ?? command?.container }
    /// Nil for a container that shares no folder with this Mac.
    var folder: String? { root.hasPrefix("/") ? root : nil }

    func set(_ new: SiteState) {
        guard new != state else { return }
        // Keep the clock running when only the wording of an error changes.
        if case .broken = new, case .broken = state {} else { stateSince = Date() }
        state = new
    }

    func reset() {
        image = nil; responseText = nil; overlayError = nil; httpError = nil; latency = nil
        needsShot = false; lastShot = .distantPast; watcher = nil; lookAgain = nil; failedShots = 0
    }

    /// Combines what the page shows with what the server answered.
    func refreshHealth() {
        switch state {
        case .stopping, .refusedToStop, .stopped, .failedToStart: return
        default: break
        }
        if let error = overlayError ?? httpError { set(.broken(error)) }
        else if failedProbes >= 3 { set(.notAnswering) }
        else if latency != nil { set(.up) }
    }
}
