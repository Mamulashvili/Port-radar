import XCTest
@testable import PortRadarCore

final class CoreTests: XCTestCase {
    private var folder: URL!
    private var spawned: [pid_t] = []

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("portradar-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() {
        // Each start gets its own session, so its group holds only what this test created.
        for pid in spawned { kill(-pid, SIGKILL) }
        try? FileManager.default.removeItem(at: folder)
    }

    private func write(_ name: String, _ text: String) throws {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
    private func process(_ pid: pid_t, parent: pid_t, group: pid_t = 50, name: String, path: String = "/opt/bin/x") -> ProcessSnapshot {
        ProcessSnapshot(pid: pid, parent: parent, group: group, user: getuid(), started: 1, name: name, path: path, cwd: folder.path, memory: 10)
    }
    private func classify(_ list: [ProcessSnapshot], _ listeners: [(Int, pid_t)], _ commands: [pid_t: [String]] = [:]) -> [DevServer] {
        let scan = Scan(processes: Dictionary(uniqueKeysWithValues: list.map { ($0.pid, $0) }), listeners: listeners.map { Listener(port: $0.0, pid: $0.1) })
        return Servers.classify(scan, home: "/nowhere", command: { commands[$0] }).servers
    }
    private func waitFor(_ seconds: Double = 15, _ check: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if check() { return true }; try? await Task.sleep(for: .milliseconds(100)) }
        return check()
    }

    // MARK: What gets stopped

    func testClimbsToNpmButNotTheTerminalShell() throws {
        try write("package.json", #"{"name":"shop"}"#)
        let servers = classify([process(1, parent: 0, name: "launchd"), process(10, parent: 1, group: 10, name: "zsh"),
                                process(50, parent: 10, name: "npm"), process(51, parent: 50, name: "node"), process(52, parent: 51, name: "node")],
                               [(3000, 52)], [10: ["-zsh"]])
        XCTAssertEqual(servers.first?.top.pid, 50)
        XCTAssertEqual(Set(servers.first?.members.map(\.pid) ?? []), [50, 51, 52])
        XCTAssertEqual(servers.first?.project.name, "shop")
    }

    func testNeverIncludesACodingAgent() throws {
        try write("package.json", "{}")
        let servers = classify([process(50, parent: 1, name: "node"), process(51, parent: 50, name: "zsh"), process(52, parent: 51, name: "node")],
                               [(3000, 52)], [50: ["node", "/usr/local/bin/claude"], 51: ["zsh", "-c", "npm run dev"]])
        XCTAssertEqual(servers.first?.top.pid, 51)
    }

    func testNeverIncludesAnInteractiveShellInTheSameGroup() throws {
        try write("package.json", "{}")
        let servers = classify([process(50, parent: 1, name: "zsh"), process(51, parent: 50, name: "node")], [(3000, 51)], [50: ["-zsh"]])
        XCTAssertEqual(servers.first?.top.pid, 51)
    }

    func testStopsOneOfTwoServersUnderASharedRunner() throws {
        try write("package.json", "{}")
        let servers = classify([process(50, parent: 1, name: "node"), process(51, parent: 50, name: "node"), process(52, parent: 50, name: "node")],
                               [(3000, 51), (3001, 52)], [:])
        XCTAssertEqual(servers.map(\.top.pid), [51, 52])
    }

    func testDatabasesAndAppsAreNotDevServers() throws {
        try write("package.json", "{}")
        XCTAssertTrue(classify([process(50, parent: 1, name: "postgres"), process(51, parent: 1, name: "Helper", path: "/Applications/X.app/Contents/MacOS/Helper")],
                               [(5432, 50), (4000, 51)]).isEmpty)
    }

    func testAReusedPidIsNeverSignalled() async throws {
        let pid = try Control.start(SavedCommand(arguments: ["sleep", "30"], directory: folder.path, port: nil), log: folder.appendingPathComponent("log"))
        spawned.append(pid)
        let real = try XCTUnwrap(ProcessTable.snapshot(pid))
        let stale = ProcessSnapshot(pid: pid, parent: real.parent, group: real.group, user: real.user, started: real.started - 100,
                                    name: real.name, path: real.path, cwd: real.cwd, memory: 0)
        let result = await Control.stop([stale], force: true, wait: 0.3)
        XCTAssertEqual(result, .stopped)
        XCTAssertNotNil(ProcessTable.snapshot(pid), "the innocent process must survive")
    }

    // MARK: Real processes

    func testStartFindStopRoundTrip() async throws {
        try write("package.json", #"{"name":"it's real"}"#)
        try write("server's.js", "require('http').createServer((q,r)=>r.end('hi')).listen(process.env.PORT,'127.0.0.1')")
        let port = 47000 + Int.random(in: 0..<900)
        let command = SavedCommand(arguments: ["node", "server's.js"], directory: folder.path, port: String(port))
        spawned.append(try Control.start(command, log: folder.appendingPathComponent("log")))
        var found: DevServer?
        let up = await waitFor { found = Servers.classify(ProcessTable.scan()).servers.first { $0.port == port }; return found != nil }
        XCTAssertTrue(up)
        let server = try XCTUnwrap(found)
        XCTAssertEqual(server.project.name, "it's real")
        XCTAssertGreaterThan(server.memory, 1_000_000)
        XCTAssertEqual(SavedCommand(server)?.port, String(port))
        XCTAssertEqual(SavedCommand(server)?.arguments.last, "server's.js")
        let result = await Control.stop(server.members)
        XCTAssertEqual(result, .stopped)
        XCTAssertFalse(Servers.classify(ProcessTable.scan()).servers.contains { $0.port == port })
    }

    func testStubbornProcessIsReportedThenForced() async throws {
        try write("package.json", "{}")
        try write("s.js", "process.on('SIGTERM',()=>{});require('http').createServer().listen(process.env.PORT)")
        let port = 48000 + Int.random(in: 0..<900)
        spawned.append(try Control.start(SavedCommand(arguments: ["node", "s.js"], directory: folder.path, port: String(port)), log: folder.appendingPathComponent("log")))
        var found: DevServer?
        _ = await waitFor { found = Servers.classify(ProcessTable.scan()).servers.first { $0.port == port }; return found != nil }
        let server = try XCTUnwrap(found)
        let polite = await Control.stop(server.members, wait: 1)
        XCTAssertEqual(polite, .stillRunning)
        let forced = await Control.stop(server.members, force: true, wait: 3)
        XCTAssertEqual(forced, .stopped)
    }

    // MARK: Projects and errors

    func testBranchInAWorktree() throws {
        try write("main/.git/worktrees/x/HEAD", "ref: refs/heads/feat/checkout\n")
        try write("x/.git", "gitdir: \(folder.path)/main/.git/worktrees/x\n")
        try write("x/package.json", #"{"name":"shop"}"#)
        try write("x/src/a.ts", "")
        let project = Project.find(from: folder.appendingPathComponent("x/src").path, home: "/nowhere")
        XCTAssertEqual(project?.branch, "feat/checkout")
        XCTAssertEqual(project?.name, "shop")
    }

    func testErrorLocation() throws {
        try write("src/App.jsx", "")
        let error = SiteError.parse(title: "Build failed", message: "Failed to resolve import \"./Paymnt\" from \"src/App.jsx\". Does the file exist?",
                                    file: "\(folder.path)/src/App.jsx:3:17", root: folder.path)
        XCTAssertEqual(error.file, "src/App.jsx")
        XCTAssertEqual(error.line, 3)
    }

    func testErrorLocationCannotLeaveTheProject() throws {
        XCTAssertNil(SiteError.parse(title: "", message: "x", file: "../../../../etc/hosts.json:1", root: folder.path).file)
        XCTAssertNil(SiteError.parse(title: "", message: "x", file: "/etc/passwd.js:1", root: folder.path).file)
    }

    func testErrorPrefersTheMentionWithALine() throws {
        try write("app/page.js", "")
        let error = SiteError.parse(title: "", message: "Module not found", file: "./app/page.js\n./app/page.js:3:1\nModule not found", root: folder.path)
        XCTAssertEqual(error.line, 3)
    }

    func testNextStyleLocation() throws {
        try write("app/page.js", "")
        XCTAssertEqual(SiteError.parse(title: "", message: "Module not found", file: "./app/page.js (3:1)Error: Module not found", root: folder.path).line, 3)
    }

    func testRestoresNpmSeparatorOnlyForScriptArguments() {
        let vite = [["node", "vite", "--port", "5199"]]
        XCTAssertEqual(SavedCommand.restoringSeparator(["npm", "run", "dev", "--port", "5199"], received: vite), ["npm", "run", "dev", "--", "--port", "5199"])
        XCTAssertEqual(SavedCommand.restoringSeparator(["npm", "run", "dev", "--workspace", "web"], received: vite), ["npm", "run", "dev", "--workspace", "web"])
        XCTAssertEqual(SavedCommand.restoringSeparator(["npm", "run", "dev", "--workspace", "web", "--port", "5199"], received: vite),
                       ["npm", "run", "dev", "--workspace", "web", "--", "--port", "5199"])
        XCTAssertEqual(SavedCommand.restoringSeparator(["npm", "run", "dev"], received: vite), ["npm", "run", "dev"])
    }

    func testWatcherSeesSourcesAndIgnoresBuildOutput() async throws {
        let count = Counter()
        try write("src/a.ts", "1")
        try await Task.sleep(for: .milliseconds(700))
        let watcher = await MainActor.run { FolderWatcher(folder: folder.path) { count.value += 1 } }
        try await Task.sleep(for: .milliseconds(500))
        try write("node_modules/x/index.js", "1"); try write(".next/server/page.js", "1"); try write("dist/a.js", "1"); try write("server.log", "1"); try write("next-env.d.ts", "1")
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(count.value, 0)
        try write("src/a.ts", "2")
        let seen = await waitFor(4) { count.value > 0 }
        XCTAssertTrue(seen)
        await MainActor.run { withExtendedLifetime(watcher) {} }
    }

    func testWatchRootIsTheRepository() throws {
        try write(".git/HEAD", "ref: refs/heads/main"); try write("apps/web/package.json", "{}")
        XCTAssertEqual(Project.watchRoot(folder.path + "/apps/web", home: "/nowhere"), folder.path)
    }

    func testQuoting() {
        XCTAssertEqual(Control.quote(["npm", "run", "dev"]), "npm run dev")
        XCTAssertEqual(Control.quote(["a b", "it's", "$(x)", ""]), #"'a b' 'it'\''s' '$(x)' ''"#)
    }
}

private final class Counter: @unchecked Sendable { var value = 0 }
