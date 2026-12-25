import AppKit
import Combine
import SwiftUI

@main
@MainActor
enum Main {
    static let delegate = AppDelegate()
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let store = Store()
    private lazy var panel = BoardPanel(store: store)
    private var item: NSStatusItem!
    private let popover = NSPopover()
    private var columnsWatch: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        replaceOlderCopies()
        UserDefaults.standard.register(defaults: ["columns": 3])
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: MenuView(store: store) { [weak self] in self?.bringForward() })

        place()
        panel.delegate = self
        panel.orderFrontRegardless()
        store.boardIsVisible = { [weak self] in self.map { Debug.assumesVisible || $0.popover.isShown || $0.panel.occlusionState.contains(.visible) } ?? false }
        store.onChange = { [weak self] in self?.refresh() }
        columnsWatch = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main).sink { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        NotificationCenter.default.addObserver(self, selector: #selector(keepOnScreen), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        refresh()
        store.run()
    }

    /// Two copies would draw two boards and cost twice as much, so the one just opened wins.
    private func replaceOlderCopies() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        for copy in NSRunningApplication.runningApplications(withBundleIdentifier: id) where copy.processIdentifier != getpid() { copy.terminate() }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        if panel.occlusionState.contains(.visible) { store.scanNow() }
    }

    private func refresh() {
        panel.fit(cards: store.visible.count, columns: UserDefaults.standard.integer(forKey: "columns"))
        guard let button = item.button else { return }
        let broken = store.brokenCount
        button.image = Self.icon
        button.imagePosition = .imageLeading
        button.contentTintColor = broken > 0 ? .systemOrange : nil
        let title = broken > 0 ? " \(broken) broken" : " \(store.runningCount)"
        button.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.menuBarFont(ofSize: 0), .foregroundColor: broken > 0 ? NSColor.systemOrange : NSColor.labelColor])
    }

    var menuIcon: NSImage? { item.button?.image }

    /// The logo reduced to one color, so macOS can tint it for any menu bar.
    private static let icon: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()
            for radius in [6.7, 3.3] {
                let ring = NSBezierPath(ovalIn: NSRect(x: 8 - radius, y: 8 - radius, width: radius * 2, height: radius * 2))
                ring.lineWidth = 1.4
                ring.stroke()
            }
            NSBezierPath(ovalIn: NSRect(x: 6.9, y: 6.9, width: 2.2, height: 2.2)).fill()
            let card = NSRect(x: 10.2, y: 10.4, width: 7.2, height: 5.8)
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(roundedRect: card.insetBy(dx: -1.3, dy: -1.3), xRadius: 2.8, yRadius: 2.8).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSBezierPath(roundedRect: card, xRadius: 1.6, yRadius: 1.6).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Port Radar"
        return image
    }()

    @objc private func togglePopover() {
        guard let button = item.button else { return }
        if popover.isShown { return popover.performClose(nil) }
        NSApp.activate()
        store.scanNow()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    /// Lifts the board above other windows until you click somewhere else.
    private func bringForward() {
        popover.performClose(nil)
        panel.level = .floating
        panel.makeKeyAndOrderFront(nil)
    }
    func windowDidResignKey(_ notification: Notification) { panel.level = BoardPanel.resting; panel.orderFrontRegardless() }

    // MARK: Position

    private func place() {
        if let saved = UserDefaults.standard.string(forKey: "corner") {
            let corner = NSPointFromString(saved)
            panel.setFrameTopLeftPoint(corner)
        } else if let screen = NSScreen.main {
            panel.setFrameTopLeftPoint(NSPoint(x: screen.visibleFrame.minX + 14, y: screen.visibleFrame.maxY - 4))
        }
        keepOnScreen()
    }
    func windowDidMove(_ notification: Notification) {
        UserDefaults.standard.set(NSStringFromPoint(NSPoint(x: panel.frame.minX, y: panel.frame.maxY)), forKey: "corner")
    }
    @objc private func keepOnScreen() {
        let corner = NSRect(x: panel.frame.minX, y: panel.frame.maxY - 120, width: 120, height: 120)
        guard !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(corner) }), let screen = NSScreen.main else { return }
        panel.setFrameTopLeftPoint(NSPoint(x: screen.visibleFrame.minX + 14, y: screen.visibleFrame.maxY - 4))
    }
}
