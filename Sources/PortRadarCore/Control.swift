import Darwin
import Foundation

public enum StopResult: Equatable, Sendable { case stopped, stillRunning }

public enum Control {
    /// Asks every process of a server to quit, then waits. Never forces on its own.
    public static func stop(_ members: [ProcessSnapshot], force: Bool = false, wait: TimeInterval = 5) async -> StopResult {
        for process in members where isSame(process) { kill(process.pid, force ? SIGKILL : SIGTERM) }
        let deadline = Date().addingTimeInterval(wait)
        while Date() < deadline {
            if !members.contains(where: isSame) { return .stopped }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return members.contains(where: isSame) ? .stillRunning : .stopped
    }

    /// True only if the pid still belongs to the process we saw, and to this user.
    static func isSame(_ process: ProcessSnapshot) -> Bool {
        guard process.pid > 1, process.pid != getpid(), process.user == getuid(),
              let now = ProcessTable.snapshot(process.pid) else { return false }
        return now.started == process.started
    }

    public static func quote(_ arguments: [String]) -> String {
        arguments.map { argument in
            let safe = !argument.isEmpty && argument.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || "-_./:=@%+,".contains($0) }
            return safe ? argument : "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }.joined(separator: " ")
    }

    /// Starts a saved command in its own session, so it outlives this app, with output going to `log`.
    @discardableResult
    public static func start(_ command: SavedCommand, log: URL) throws -> pid_t {
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, log.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)
        posix_spawn_file_actions_addchdir_np(&actions, command.directory)

        var environment = ProcessInfo.processInfo.environment
        if let port = command.port { environment["PORT"] = port }
        // A login, interactive shell so nvm, fnm, pyenv and similar tools are set up as in a terminal.
        let arguments = ["/bin/zsh", "-l", "-i", "-c", "exec " + quote(command.arguments)]
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        let code = posix_spawn(&pid, "/bin/zsh", &actions, &attributes, &argv, &envp)
        guard code == 0 else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        // Collect the exit status, or a failed start would linger as a zombie.
        DispatchQueue.global(qos: .utility).async { var status: Int32 = 0; waitpid(pid, &status, 0) }
        return pid
    }
}

public struct SavedCommand: Codable, Hashable, Sendable {
    public let arguments: [String]
    public let directory: String
    public let port: String?
    /// Set when starting means asking Docker, not running `arguments`.
    public let container: ContainerRef?
    public init(arguments: [String], directory: String, port: String?, container: ContainerRef? = nil) {
        self.arguments = arguments; self.directory = directory; self.port = port; self.container = container
    }
    public init?(_ server: DevServer) {
        if let container = server.container {
            self.init(arguments: ["docker", "start", container.ref.name], directory: server.project.root, port: nil, container: container.ref)
            return
        }
        guard let top = server.top, let command = ProcessTable.command(top.pid) else { return nil }
        var arguments = command.arguments
        // npm retitles itself as one string, "npm run dev".
        if arguments.count == 1, arguments[0].contains(" "), !FileManager.default.fileExists(atPath: arguments[0]) {
            arguments = arguments[0].split(separator: " ").map(String.init)
            let received = server.members.dropFirst().compactMap { ProcessTable.command($0.pid)?.arguments }
            arguments = Self.restoringSeparator(arguments, received: received)
        }
        self.init(arguments: arguments, directory: top.cwd, port: command.port)
    }

    /// npm's title drops the `--` in `npm run dev -- --port 4000`, and without it npm keeps the
    /// flags for itself. Whatever a child received at the end of its command line belonged after it.
    static func restoringSeparator(_ title: [String], received: [[String]]) -> [String] {
        guard title.first == "npm", title.count > 2, !title.contains("--") else { return title }
        let firstExtra = ["run", "run-script"].contains(title[1]) ? 3 : 2
        guard title.count > firstExtra else { return title }
        for index in firstExtra..<title.count where received.contains(where: { $0.suffix(title.count - index) == title[index...] }) {
            return Array(title[..<index]) + ["--"] + Array(title[index...])
        }
        return title
    }
}
