import CoreServices
import Foundation

/// Reports when source files change, using the system's own file events. Costs nothing while nothing changes.
public final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: @Sendable () -> Void
    private let root: String

    public init(folder: String, onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
        // File events report real paths, so /tmp arrives as /private/tmp.
        root = realpath(folder, nil).map { path in defer { free(path) }; return String(cString: path) } ?? folder
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let changed = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            if changed.contains(where: { FolderWatcher.matters($0, in: watcher.root) }) { watcher.onChange() }
        }
        let flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer
        stream = FSEventStreamCreate(nil, callback, &context, [folder] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, UInt32(flags))
        guard let stream else { return }
        // The main queue also owns `deinit`, so a callback never meets a freed watcher.
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    static let skippedFolders: Set<String> = ["node_modules", "dist", "build", "out", "target", "coverage", "vendor", "tmp", "logs", "log",
                                              "__pycache__", "venv", "test-results", "playwright-report"]
    static let sources: Set<String> = ["ts", "tsx", "js", "jsx", "mjs", "cjs", "vue", "svelte", "astro", "html", "css", "scss", "sass", "less", "json",
                                       "md", "mdx", "graphql", "py", "rb", "erb", "php", "go", "rs", "java", "kt", "ex", "exs", "heex", "env",
                                       "svg", "png", "jpg", "jpeg", "webp", "yml", "yaml", "toml"]

    /// Ignores build output, or taking a preview could trigger the next one.
    static func matters(_ path: String, in root: String) -> Bool {
        guard path.hasPrefix(root + "/") else { return false }
        let parts = path.dropFirst(root.count + 1).split(separator: "/")
        guard let file = parts.last, file != "next-env.d.ts" else { return false }
        if parts.dropLast().contains(where: { skippedFolders.contains(String($0)) || $0.hasPrefix(".") }) { return false }
        return file.hasPrefix(".env") || sources.contains((String(file) as NSString).pathExtension.lowercased())
    }
}

extension Project {
    /// The repository around a project, so edits to shared packages count too.
    public static func watchRoot(_ root: String, home: String = NSHomeDirectory()) -> String {
        var folder = URL(fileURLWithPath: root)
        while folder.path != "/", folder.path != home {
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) { return folder.path }
            folder.deleteLastPathComponent()
        }
        return root
    }
}
