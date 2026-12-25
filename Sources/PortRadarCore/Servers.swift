import Foundation

public struct DevServer: Hashable, Sendable, Identifiable {
    public let port: Int
    public let project: Project
    /// Everything that stops with it, outermost first, such as `npm run dev`. Empty for a container.
    public let members: [ProcessSnapshot]
    public let container: Container?
    /// Changes whenever the server is a new one, even on the same port.
    public let instance: String

    /// The outermost process that belongs to this server.
    public var top: ProcessSnapshot? { members.first }

    init(port: Int, project: Project, listener: ProcessSnapshot, members: [ProcessSnapshot]) {
        self.port = port; self.project = project; self.members = members
        container = nil
        instance = "\(listener.pid) \(listener.started)"
    }
    init(port: Int, project: Project, container: Container) {
        self.port = port; self.project = project; self.container = container
        members = []
        instance = container.id
    }

    public var id: String { DevServer.id(root: project.root, port: port) }
    public var memory: UInt64 { container?.memory ?? members.reduce(0) { $0 + $1.memory } }
    public static func id(root: String, port: Int) -> String { "\(root):\(port)" }
}

public struct OtherPort: Hashable, Sendable, Identifiable {
    public let port: Int
    public let name: String
    public var id: Int { port }
}

public enum Servers {
    static let runners: Set<String> = ["node", "npm", "npx", "pnpm", "yarn", "bun", "bunx", "deno", "next", "vite", "nodemon", "tsx",
                                       "turbo", "concurrently", "python", "python3", "Python", "uvicorn", "gunicorn", "flask",
                                       "ruby", "rails", "puma", "bundle", "php", "cargo", "go", "air", "sh", "bash", "zsh"]
    static let notServers: Set<String> = ["postgres", "mysqld", "mariadbd", "redis-server", "mongod", "memcached", "nginx", "ollama",
                                          "claude", "codex", "adb", "sshd", "ssh"]

    /// Splits listeners into dev servers and everything else.
    public static func classify(_ scan: Scan, user: uid_t = getuid(), home: String = NSHomeDirectory(),
                                command: (pid_t) -> [String]? = { ProcessTable.command($0)?.arguments })
        -> (servers: [DevServer], others: [OtherPort]) {
        var servers: [String: DevServer] = [:]
        var others: [Int: OtherPort] = [:]
        let children = Dictionary(grouping: scan.processes.values, by: \.parent)
        let listening = Set(scan.listeners.map(\.pid))
        // Debug and websocket ports: keep only the lowest port of a process as its card.
        var mainPort: [pid_t: Int] = [:]
        for item in scan.listeners { mainPort[item.pid] = min(item.port, mainPort[item.pid] ?? .max) }

        for item in scan.listeners {
            guard let process = scan.processes[item.pid] else { continue }
            let isApp = process.path.contains(".app/Contents/") && !process.path.contains("Python.app")
            guard process.user == user, !isApp, !process.path.hasPrefix("/System/"), !process.path.hasPrefix("/usr/libexec/"),
                  !notServers.contains(process.name), !process.path.contains("/.vscode/"), !process.path.contains("/.cursor/"),
                  mainPort[item.pid] == item.port,
                  !isAgent(command(item.pid)),
                  let project = Project.find(from: process.cwd, home: home) else {
                others[item.port] = OtherPort(port: item.port, name: process.name)
                continue
            }
            let top = topProcess(process, scan: scan, children: children, listening: listening, command: command)
            let server = DevServer(port: item.port, project: project, listener: process,
                                   members: [top] + descendants(of: top.pid, children: children))
            // Forked workers share one port; keep the version that covers the most processes.
            if server.members.count > servers[server.id]?.members.count ?? 0 { servers[server.id] = server }
        }
        let shown = Set(servers.values.map(\.port))
        return (servers.values.sorted { ($0.port, $0.project.root) < ($1.port, $1.project.root) },
                others.values.filter { !shown.contains($0.port) }.sorted { $0.port < $1.port })
    }

    /// Climbs from the listener to the command that started it, without ever reaching a
    /// terminal, an editor, a coding agent, or a runner that also owns another server.
    static func topProcess(_ start: ProcessSnapshot, scan: Scan, children: [pid_t: [ProcessSnapshot]],
                           listening: Set<pid_t>, command: (pid_t) -> [String]?) -> ProcessSnapshot {
        var current = start
        while let parent = scan.processes[current.parent], parent.pid > 1, parent.user == start.user,
              parent.group == start.group, runners.contains(parent.name) {
            let arguments = command(parent.pid)
            if isAgent(arguments) || isInteractiveShell(parent.name, arguments) { break }
            let others = descendants(of: parent.pid, children: children)
                .filter { listening.contains($0.pid) && $0.pid != start.pid }
            let mine = Set(descendants(of: current.pid, children: children).map(\.pid) + [current.pid])
            if others.contains(where: { !mine.contains($0.pid) }) { break }
            current = parent
        }
        return current
    }

    static func isAgent(_ arguments: [String]?) -> Bool {
        (arguments ?? []).prefix(2).contains { argument in
            let name = (argument as NSString).lastPathComponent.lowercased()
            return ["claude", "codex", "gemini", "opencode", "aider"].contains(name) || argument.contains("claude-code")
        }
    }

    /// A shell with no script or -c argument is someone's prompt, not part of a server.
    static func isInteractiveShell(_ name: String, _ arguments: [String]?) -> Bool {
        guard ["sh", "bash", "zsh"].contains(name) else { return false }
        guard let arguments else { return true }
        return !arguments.dropFirst().contains { !$0.hasPrefix("-") }
    }

    static func descendants(of pid: pid_t, children: [pid_t: [ProcessSnapshot]]) -> [ProcessSnapshot] {
        var result: [ProcessSnapshot] = [], queue = [pid], seen: Set<pid_t> = [pid]
        while let next = queue.popLast() {
            for child in children[next] ?? [] where seen.insert(child.pid).inserted {
                result.append(child); queue.append(child.pid)
            }
        }
        return result
    }
}
