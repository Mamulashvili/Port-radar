import Foundation

public struct Project: Hashable, Sendable {
    public let root: String
    public let name: String
    public let branch: String?

    init(root: String, name: String, branch: String?) { self.root = root; self.name = name; self.branch = branch }

    /// A Compose folder with no package.json or similar in it.
    init(folder: String) {
        self.init(root: folder, name: (folder as NSString).lastPathComponent, branch: Self.branch(from: URL(fileURLWithPath: folder)))
    }

    /// A container that shares no folder with this Mac. Its root is a label, not a path.
    init(container: String) { self.init(root: "docker:" + container, name: container, branch: nil) }

    func named(_ name: String) -> Project { Project(root: root, name: name, branch: branch) }

    static let markers = ["package.json", "Cargo.toml", "go.mod", "pyproject.toml", "requirements.txt", "manage.py",
                          "Gemfile", "composer.json", "mix.exs", "deno.json", "pom.xml", "build.gradle", "index.html"]

    /// The nearest folder at or above `directory` that looks like a project, staying inside the home folder.
    public static func find(from directory: String, home: String = NSHomeDirectory()) -> Project? {
        var folder = URL(fileURLWithPath: directory)
        let files = FileManager.default
        while folder.path != "/", folder.path != home, !folder.path.hasPrefix(home + "/Library/Containers") {
            let found = markers.contains { files.fileExists(atPath: folder.appendingPathComponent($0).path) }
            if found || files.fileExists(atPath: folder.appendingPathComponent(".git").path) {
                return Project(root: folder.path, name: name(at: folder), branch: branch(from: folder))
            }
            folder.deleteLastPathComponent()
        }
        return nil
    }

    private static func name(at folder: URL) -> String {
        if let data = try? Data(contentsOf: folder.appendingPathComponent("package.json")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let name = json["name"] as? String, !name.isEmpty { return name }
        return folder.lastPathComponent
    }

    /// Reads .git directly, which avoids starting a git process on every scan. Handles worktrees.
    static func branch(from start: URL) -> String? {
        var folder = start
        while folder.path != "/" {
            var git = folder.appendingPathComponent(".git")
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: git.path, isDirectory: &isFolder) {
                if !isFolder.boolValue {
                    guard let link = try? String(contentsOf: git, encoding: .utf8), link.hasPrefix("gitdir: ") else { return nil }
                    let target = link.dropFirst(8).trimmingCharacters(in: .whitespacesAndNewlines)
                    git = URL(fileURLWithPath: target, relativeTo: folder)
                }
                guard let head = try? String(contentsOf: git.appendingPathComponent("HEAD"), encoding: .utf8) else { return nil }
                let value = head.trimmingCharacters(in: .whitespacesAndNewlines)
                return value.hasPrefix("ref: refs/heads/") ? String(value.dropFirst(16)) : String(value.prefix(7))
            }
            folder.deleteLastPathComponent()
        }
        return nil
    }
}
