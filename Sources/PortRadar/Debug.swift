import AppKit
import SwiftUI
import PortRadarCore

/// Hooks for the end-to-end test. In release builds they do nothing.
@MainActor
enum Debug {
    #if DEBUG
    private static let environment = ProcessInfo.processInfo.environment
    private static let only = environment["PORTRADAR_ONLY"]
    private static let folder = environment["PORTRADAR_TEST_DIR"].map(URL.init(fileURLWithPath:))
    static var isFiltering: Bool { only != nil }
    /// Keeps test timing the same whether or not windows cover the board.
    static let assumesVisible = environment["PORTRADAR_VISIBLE"] != nil
    static func includes(_ server: DevServer) -> Bool { only.map { $0.split(separator: ",").contains { server.project.root.hasPrefix($0) } } ?? true }

    static func record(_ overlay: [String: String]?) {
        guard let folder, let overlay else { return }
        try? "\(overlay)".write(to: folder.appendingPathComponent("overlay-\(overlay["file"]?.contains("page.js") == true ? "next" : "vite").txt"), atomically: true, encoding: .utf8)
    }

    static func tick(_ store: Store) {
        guard let folder else { return }
        let state = store.sites.map { "\($0.port) \($0.name) hidden=\($0.hidden) page=\($0.image != nil) \($0.state)" }.joined(separator: "\n") + "\nshots=\(store.shotCount)"
        try? state.write(to: folder.appendingPathComponent("state.txt"), atomically: true, encoding: .utf8)
        let inbox = folder.appendingPathComponent("command.txt")
        guard let line = try? String(contentsOf: inbox, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: inbox)
        let words = line.split(whereSeparator: \.isWhitespace)
        if words.first == "snap" { Task { await snap(store, into: folder) }; return }
        guard words.count == 2, let site = store.sites.first(where: { String($0.port) == words[1] }) else { return }
        switch words[0] {
        case "stop": store.stop(site)
        case "start": store.start(site)
        case "hide": store.toggleHidden(site)
        default: break
        }
    }

    /// Draws the board and menu to files. The live wallpaper blur cannot be drawn this way.
    private static func snap(_ store: Store, into folder: URL) async {
        guard let panel = NSApp.windows.first(where: { $0 is BoardPanel }), let board = panel.contentView else { return }
        for (name, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            panel.appearance = NSAppearance(named: look)
            try? await Task.sleep(for: .milliseconds(500))
            write(board, look == .aqua ? NSColor(red: 0.7, green: 0.8, blue: 0.93, alpha: 1) : NSColor(red: 0.13, green: 0.18, blue: 0.3, alpha: 1), to: folder.appendingPathComponent("board-\(name).png"))
        }
        panel.appearance = nil
        let menu = NSHostingView(rootView: MenuView(store: store) {})
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -5000, y: -5000), size: menu.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = menu
        window.orderBack(nil)
        try? await Task.sleep(for: .milliseconds(400))
        write(menu, .windowBackgroundColor, to: folder.appendingPathComponent("menu.png"))
        window.close()
        if let icon = (NSApp.delegate as? AppDelegate)?.menuIcon { try? icon.tiffRepresentation?.write(to: folder.appendingPathComponent("icon.tiff")) }
    }

    private static func write(_ view: NSView, _ backdrop: NSColor, to url: URL) {
        // Twice the size, so pictures for the README stay sharp.
        let size = view.bounds.size
        func canvas() -> NSBitmapImageRep? {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            rep?.size = size
            return rep
        }
        guard let layer = canvas(), let result = canvas() else { return }
        view.cacheDisplay(in: view.bounds, to: layer)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: result)
        NSGradient(starting: backdrop, ending: backdrop.blended(withFraction: 0.35, of: .systemPurple) ?? backdrop)?.draw(in: NSRect(origin: .zero, size: size), angle: -35)
        layer.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        guard let png = result.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: url)
    }
    #else
    static let isFiltering = false
    static let assumesVisible = false
    static func includes(_ server: DevServer) -> Bool { true }
    static func tick(_ store: Store) {}
    static func record(_ overlay: [String: String]?) {}
    #endif
}
