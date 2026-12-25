import Darwin
import Foundation

/// Where to find a container again, even after it has stopped.
public struct ContainerRef: Codable, Hashable, Sendable {
    public let name: String
    public let socket: String
    public init(name: String, socket: String) { self.name = name; self.socket = socket }
}

public struct Container: Hashable, Sendable {
    public struct Mount: Hashable, Sendable {
        public let source: String, destination: String
        public init(source: String, destination: String) { self.source = source; self.destination = destination }
    }
    public let id: String
    public let ref: ContainerRef
    public let image: String
    /// Published ports: the one on this Mac, and the one inside the container.
    public let ports: [Int: Int]
    /// Folders shared from this Mac.
    public let mounts: [Mount]
    public let composeProject: String?
    public let composeFolder: String?
    public let service: String?
    public var memory: UInt64 = 0

    public init(id: String, ref: ContainerRef, image: String, ports: [Int: Int], mounts: [Mount] = [],
                composeProject: String? = nil, composeFolder: String? = nil, service: String? = nil) {
        self.id = id; self.ref = ref; self.image = image; self.ports = ports; self.mounts = mounts
        self.composeProject = composeProject; self.composeFolder = composeFolder; self.service = service
    }

    init?(_ json: [String: Any], socket: String) {
        guard let id = json["Id"] as? String, let name = (json["Names"] as? [String])?.first else { return nil }
        var ports: [Int: Int] = [:]
        for port in json["Ports"] as? [[String: Any]] ?? [] where port["Type"] as? String == "tcp" {
            if let outside = port["PublicPort"] as? Int, let inside = port["PrivatePort"] as? Int { ports[outside] = inside }
        }
        let mounts = (json["Mounts"] as? [[String: Any]] ?? []).compactMap { mount -> Mount? in
            guard mount["Type"] as? String == "bind", var source = mount["Source"] as? String, let destination = mount["Destination"] as? String else { return nil }
            // Docker Desktop reports the path as its virtual machine sees it.
            if source.hasPrefix("/host_mnt/") { source = String(source.dropFirst(9)) }
            return Mount(source: source, destination: destination)
        }
        let labels = json["Labels"] as? [String: String] ?? [:]
        self.init(id: id, ref: ContainerRef(name: name.hasPrefix("/") ? String(name.dropFirst()) : name, socket: socket),
                  image: json["Image"] as? String ?? "", ports: ports, mounts: mounts, composeProject: labels["com.docker.compose.project"],
                  composeFolder: labels["com.docker.compose.project.working_dir"], service: labels["com.docker.compose.service"])
    }

    static let services: Set<String> = ["postgres", "postgresql", "postgis", "pgvector", "timescaledb", "mysql", "mariadb", "redis", "valkey", "keydb", "dragonfly",
                                        "mongo", "mongodb", "memcached", "rabbitmq", "kafka", "cp-kafka", "zookeeper", "cp-zookeeper", "nats", "elasticsearch",
                                        "opensearch", "clickhouse", "clickhouse-server", "cassandra", "cockroach", "etcd", "registry"]
    static let servicePorts: Set<Int> = [5432, 3306, 6379, 27017, 11211, 5672, 9092, 2181, 9200, 1433]
    static let debugPorts: Set<Int> = [9229, 5678, 24678, 35729]

    /// Databases and queues are listed among other ports instead of getting a card.
    var isService: Bool {
        // "docker.io/library/postgres:15@sha256:…" becomes "postgres".
        let base = image.split(separator: "@")[safe: 0]?.split(separator: "/").last?.split(separator: ":").first.map(String.init) ?? ""
        return Self.services.contains(base) || (!ports.isEmpty && ports.values.allSatisfy(Self.servicePorts.contains))
    }
    var mainPort: Int? { ports.filter { !Self.debugPorts.contains($0.value) }.keys.min() ?? ports.keys.min() }

    /// Turns paths inside the container into paths on this Mac.
    public func hostPaths(in text: String) -> String {
        var result = text
        for mount in mounts.sorted(by: { $0.destination.count > $1.destination.count }) where mount.destination != "/" {
            let pattern = "(?<![\\w./@-])" + NSRegularExpression.escapedPattern(for: mount.destination) + "/"
            result = result.replacingOccurrences(of: pattern, with: NSRegularExpression.escapedTemplate(for: mount.source) + "/", options: .regularExpression)
        }
        return result
    }

    /// The project whose code runs here: a shared folder if there is one, or else the Compose folder.
    func project(home: String) -> Project {
        let folders = mounts.map(\.source).filter { path in
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
        }
        // A folder that is itself a project wins over one that merely sits inside a project, such as ./docker/scripts.
        let found = folders.compactMap { folder in Project.find(from: folder, home: home).map { (folder: folder, project: $0) } }
        if let own = found.first(where: { $0.folder == $0.project.root }) { return own.project }
        if let composeFolder, FileManager.default.fileExists(atPath: composeFolder) {
            return Project.find(from: composeFolder, home: home) ?? Project(folder: composeFolder)
        }
        return found.first?.project ?? Project(container: ref.name)
    }
}

private extension Array { subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil } }

extension Servers {
    /// Adds a card for each container that publishes an app, and names the ports of the others.
    public static func adding(_ containers: [Container], to servers: [DevServer], _ others: [OtherPort],
                              home: String = NSHomeDirectory()) -> (servers: [DevServer], others: [OtherPort]) {
        let open = Set(others.map(\.port))
        var found: [(container: Container, port: Int, project: Project)] = []
        var names: [Int: String] = [:]
        for container in containers {
            for port in container.ports.keys { names[port] = "\(container.ref.name), Docker" }
            guard !container.isService, let port = container.mainPort, open.contains(port) else { continue }
            found.append((container, port, container.project(home: home)))
        }
        let cards = found.map { item in
            // Several services of one Compose project may have only its folder in common, so tell them apart by service.
            let folder = item.container.composeFolder
            let siblings = found.filter { folder != nil && $0.container.composeFolder == folder }.count > 1
            let shared = found.filter { $0.project.root == item.project.root }.count > 1
            var project = item.project
            if shared || (siblings && project.root == folder) {
                let name = [item.container.composeProject, item.container.service].compactMap { $0 }.joined(separator: " ")
                project = project.named(name.isEmpty ? item.container.ref.name : name)
            }
            return DevServer(port: item.port, project: project, container: item.container)
        }
        let shown = Set(cards.map(\.port))
        return ((servers + cards).sorted { ($0.port, $0.project.root) < ($1.port, $1.project.root) },
                others.filter { !shown.contains($0.port) }.map { OtherPort(port: $0.port, name: names[$0.port] ?? $0.name) })
    }
}

public enum DockerError: Error, Equatable { case notRunning, removed, failed(String) }

/// Asks Docker, OrbStack, Colima or Rancher Desktop which containers run, over their local socket.
public actor Docker {
    public init() {}

    private var known: [Container] = []
    private var knownPorts: Set<Int> = []
    private var asked = Date.distantPast
    private var portsChanged = Date.distantPast

    /// Contacts Docker only when one of its ports opens or closes, and otherwise every 15 seconds. Never when it holds no port.
    public func containers(for others: [OtherPort]) -> [Container] {
        let ports = Set(others.filter { Self.isForwarder($0.name) }.map(\.port))
        guard !ports.isEmpty else { (known, knownPorts) = ([], []); return [] }
        let now = Date()
        if ports != knownPorts { knownPorts = ports; portsChanged = now; asked = .distantPast }
        let named = Set(known.flatMap(\.ports.keys))
        // A port can open a moment before its container is listed.
        let unsettled = !ports.isSubset(of: named) && now.timeIntervalSince(portsChanged) < 10
        if unsettled || now.timeIntervalSince(asked) > 15 {
            asked = now
            if let fresh = Self.running() { known = fresh }
        }
        return known
    }

    public func forget() { asked = .distantPast }

    static func isForwarder(_ name: String) -> Bool {
        let name = name.lowercased()
        return name == "ssh" || ["docker", "orbstack", "lima", "colima", "rancher", "vpnkit"].contains { name.contains($0) }
    }

    static func sockets(home: String = NSHomeDirectory()) -> [String] {
        var seen = Set<String>()
        return [home + "/.docker/run/docker.sock", home + "/.orbstack/run/docker.sock", home + "/.colima/default/docker.sock",
                home + "/.rd/docker.sock", "/var/run/docker.sock"].filter { path in
            guard let real = realpath(path, nil) else { return false }
            defer { free(real) }
            return seen.insert(String(cString: real)).inserted
        }
    }

    /// Nil when Docker is there but does not answer, so cards do not flicker.
    static func running() -> [Container]? {
        var result: [Container] = [], answered = false
        for socket in sockets() {
            guard let reply = try? request("GET", "/containers/json", socket: socket), reply.status == 200,
                  let list = try? JSONSerialization.jsonObject(with: reply.body) as? [[String: Any]] else { continue }
            answered = true
            for item in list {
                guard var container = Container(item, socket: socket), !container.ports.isEmpty else { continue }
                if !container.isService { container.memory = memory(of: container) }
                result.append(container)
            }
        }
        return answered ? result : nil
    }

    private static func memory(of container: Container) -> UInt64 {
        guard let reply = try? request("GET", "/containers/\(container.id)/stats?stream=false&one-shot=true", socket: container.ref.socket),
              let json = try? JSONSerialization.jsonObject(with: reply.body) as? [String: Any], let memory = json["memory_stats"] as? [String: Any],
              let usage = memory["usage"] as? UInt64 else { return 0 }
        // The same number `docker stats` shows: without file cache that can be dropped.
        let cache = (memory["stats"] as? [String: Any])?["inactive_file"] as? UInt64 ?? 0
        return usage > cache ? usage - cache : usage
    }

    // MARK: Control

    /// Docker asks the container to quit, and ends it after 10 seconds if it has not.
    public static func stop(_ ref: ContainerRef, force: Bool = false) async throws { try await act(force ? "kill" : "stop?t=10", on: ref) }
    public static func start(_ ref: ContainerRef) async throws { try await act("start", on: ref) }

    private static func act(_ action: String, on ref: ContainerRef) async throws {
        try await background {
            let reply = try request("POST", "/containers/\(ref.name)/\(action)", socket: ref.socket, timeout: 40)
            switch reply.status {
            case 200..<300, 304: return   // 304: already so
            case 404: throw DockerError.removed
            default:
                let json = try? JSONSerialization.jsonObject(with: reply.body) as? [String: Any]
                throw DockerError.failed(json?["message"] as? String ?? "Docker answered \(reply.status).")
            }
        }
    }

    public static func wasRemoved(_ ref: ContainerRef) async -> Bool {
        (try? await background { try request("GET", "/containers/\(ref.name)/json", socket: ref.socket).status }) == 404
    }

    public static func log(of ref: ContainerRef) async throws -> Data {
        try await background {
            let reply = try request("GET", "/containers/\(ref.name)/logs?stdout=1&stderr=1&tail=1000", socket: ref.socket, timeout: 10)
            guard reply.status == 200 else { throw reply.status == 404 ? DockerError.removed : DockerError.failed("Docker answered \(reply.status).") }
            return plainLog(reply.body)
        }
    }

    /// Without a terminal, Docker puts an 8-byte header before each piece: stream, three zeros, length.
    static func plainLog(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        var result = Data(), index = 0
        while index + 8 <= bytes.count {
            guard bytes[index] <= 2, bytes[index + 1] == 0, bytes[index + 2] == 0, bytes[index + 3] == 0 else { return index == 0 ? data : result }
            let length = bytes[(index + 4)..<(index + 8)].reduce(0) { $0 << 8 | Int($1) }
            result.append(contentsOf: bytes[(index + 8)..<min(bytes.count, index + 8 + length)])
            index += 8 + length
        }
        return index == 0 ? data : result
    }

    private static func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in DispatchQueue.global(qos: .utility).async { done.resume(with: Result(catching: work)) } }
    }

    // MARK: Socket

    /// One HTTP/1.0 request, so the reply is never chunked and ends when the connection closes.
    static func request(_ method: String, _ path: String, socket file: String, timeout: Int = 2) throws -> (status: Int, body: Data) {
        let handle = socket(AF_UNIX, SOCK_STREAM, 0)
        guard handle >= 0 else { throw DockerError.notRunning }
        defer { close(handle) }
        var limit = timeval(tv_sec: timeout, tv_usec: 0), on: Int32 = 1
        setsockopt(handle, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(handle, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(handle, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard file.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { throw DockerError.notRunning }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: file.utf8) }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(handle, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { throw DockerError.notRunning }
        let head = Array("\(method) \(path) HTTP/1.0\r\nHost: docker\r\nContent-Length: 0\r\n\r\n".utf8)
        guard send(handle, head, head.count, 0) == head.count else { throw DockerError.notRunning }

        var reply = Data(), buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = recv(handle, &buffer, buffer.count, 0)
            if count < 0 { throw DockerError.failed("Docker did not answer in time.") }
            if count == 0 { break }
            reply.append(contentsOf: buffer[..<count])
            if reply.count > 32_000_000 { throw DockerError.failed("Docker's answer was too long.") }
        }
        guard let end = reply.range(of: Data("\r\n\r\n".utf8)), let first = String(data: reply[..<end.lowerBound], encoding: .utf8)?.split(separator: " "),
              first.count > 1, let status = Int(first[1].prefix(3)) else { throw DockerError.failed("Docker sent an unreadable answer.") }
        return (status, Data(reply[end.upperBound...]))
    }
}
