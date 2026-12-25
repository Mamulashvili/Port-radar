import Foundation

public struct SiteError: Hashable, Sendable {
    public let title: String
    public let message: String
    public let file: String?
    public let line: Int?

    public init(title: String, message: String, file: String? = nil, line: Int? = nil) {
        self.title = title; self.message = message; self.file = file; self.line = line
    }

    /// Turns a dev-server overlay's text into a short error with a location.
    public static func parse(title: String, message: String, file: String, root: String) -> SiteError {
        let place = location(in: file, root: root) ?? location(in: message, root: root)
        let lines = clean(message).components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var text = lines.first { location(in: $0, root: root) == nil } ?? lines.first ?? "Unknown error"
        text = text.replacingOccurrences(of: root + "/", with: "")
        return SiteError(title: title, message: String(text.prefix(220)), file: place?.file, line: place?.line)
    }

    static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
    }

    /// Page text is untrusted, so a location only counts if it is a real file inside the project.
    static func location(in text: String, root: String) -> (file: String, line: Int?)? {
        let pattern = #"((?:/|\./)?[\w@()\[\]./ -]+?\.(?:tsx|ts|jsx|js|mjs|cjs|vue|svelte|astro|css|scss|html|json|mdx))(?:(?::| \()(\d+))?(?:[:\s)?]|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let source = clean(text)
        var withoutLine: String?
        for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
            guard let range = Range(match.range(at: 1), in: source) else { continue }
            let raw = source[range].trimmingCharacters(in: .whitespaces)
            let base = URL(fileURLWithPath: root).resolvingSymlinksInPath()
            let url = (raw.hasPrefix("/") ? URL(fileURLWithPath: raw) : base.appendingPathComponent(raw)).resolvingSymlinksInPath()
            guard url.path.hasPrefix(base.path + "/"), !url.path.contains("/node_modules/"),
                  FileManager.default.fileExists(atPath: url.path) else { continue }
            let line = Range(match.range(at: 2), in: source).flatMap { Int(source[$0]) }
            let file = String(url.path.dropFirst(base.path.count + 1))
            if let line { return (file, line) }
            withoutLine = withoutLine ?? file
        }
        return withoutLine.map { ($0, nil) }
    }
}
