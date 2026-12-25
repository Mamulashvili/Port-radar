import AppKit
import PortRadarCore
import SwiftUI

enum Layout {
    static let card = CGSize(width: 328, height: 278)
    static let gap: CGFloat = 24
    static let margin: CGFloat = 26   // room for shadows
    static let page = CGSize(width: 304, height: 168)

    @MainActor static func size(cards: Int, columns: Int) -> CGSize {
        let across = CGFloat(max(1, min(columns, cards)))
        let down = CGFloat(max(1, (cards + columns - 1) / columns))
        return CGSize(width: across * card.width + (across - 1) * gap + margin * 2,
                      height: down * card.height + (down - 1) * gap + margin * 2)
    }
}

struct BoardView: View {
    @ObservedObject var store: Store
    @AppStorage("columns") private var columns = 3

    var body: some View {
        let sites = store.visible
        let across = max(1, min(columns, sites.count))
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(Layout.card.width), spacing: Layout.gap), count: across), spacing: Layout.gap) {
            if sites.isEmpty { EmptyCard() }
            ForEach(sites) { CardView(site: $0, store: store) }
        }
        .padding(Layout.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

struct EmptyCard: View {
    var body: some View {
        VStack(spacing: 6) {
            Text("All quiet on localhost").font(.system(size: 17, weight: .semibold))
            Text("Start a dev server and it appears here.").font(.system(size: 13)).foregroundStyle(.secondary)
        }
        .frame(width: Layout.card.width, height: Layout.card.height)
        .modifier(Glass(dashed: true))
    }
}

struct CardView: View {
    @ObservedObject var site: Site
    let store: Store

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            preview
                .frame(width: Layout.page.width, height: Layout.page.height)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            HStack(spacing: 12) {
                Text(String(site.port)).font(.system(size: 25, weight: .semibold, design: .monospaced))
                VStack(alignment: .leading, spacing: 1) {
                    Text(site.name).font(.system(size: 14, weight: .semibold))
                    Text(details).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .lineLimit(1).truncationMode(.middle)
            }
            .padding(.horizontal, 4)
            HStack(spacing: 6) {
                TimelineView(.periodic(from: .now, by: 15)) { status(at: $0.date) }
                Spacer(minLength: 4)
                actions
            }
            .padding(.leading, 4).padding(.trailing, 2)
        }
        .padding(12)
        .frame(width: Layout.card.width, height: Layout.card.height)
        .modifier(Glass(dashed: !site.isRunning && site.state != .starting))
        .contextMenu {
            Button("Copy URL") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("http://localhost:\(site.port)", forType: .string)
            }
            if site.isRunning { Button("Refresh preview") { store.refreshPreview(site) } }
            Button("Preview a different page…") { askForPage() }
            if let folder = site.folder { Button("Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: folder)) } }
            if site.container != nil || FileManager.default.fileExists(atPath: site.log.path) { Button("Open log") { store.openLog(site) } }
            Divider()
            Button("Hide from desktop") { store.toggleHidden(site) }
            if !site.isRunning { Button("Forget this site") { store.forget(site) } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(site.name) on port \(String(site.port))")
    }

    /// Useful when the home page is only a sign-in form.
    private func askForPage() {
        let field = NSTextField(string: site.previewPath)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        let alert = NSAlert()
        alert.messageText = "Which page of \(site.name) should the card show?"
        alert.informativeText = "For example /products"
        alert.accessoryView = field
        alert.addButton(withTitle: "Show page")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn { store.setPreviewPath(field.stringValue, for: site) }
    }

    private var details: String {
        let folder = site.branch ?? site.folder.map { ($0 as NSString).lastPathComponent }
        let place = [folder, site.container == nil ? nil : "Docker"].compactMap { $0 }.joined(separator: ", ")
        guard site.isRunning else { return place }
        return place + ", " + memory
    }

    private var memory: String {
        let megabytes = Double(site.memory) / 1_048_576
        return megabytes < 1000 ? "\(Int(megabytes.rounded())) MB" : String(format: "%.1f GB", megabytes / 1024)
    }

    @ViewBuilder private var preview: some View {
        ZStack {
            if let image = site.image {
                Image(nsImage: image).resizable().interpolation(.high)
                    .saturation(site.state == .starting ? 0 : 1).opacity(site.state == .starting ? 0.5 : 1)
                    .accessibilityHidden(true)
            }
            switch site.state {
            case .broken(let error): ErrorPane(title: error.title, place: place(error), message: error.message)
            case .notAnswering: ErrorPane(title: "No answer", place: nil, message: site.container == nil ? "It is still running and holding the port."
                : "The container is running, but nothing inside it answers. Right-click the card to open its log.")
            case .failedToStart: ErrorPane(title: "Didn't start", place: nil, message: site.startProblem ?? "Right-click the card to open the log.")
            case .stopped: Text("Not running").font(.system(size: 13)).foregroundStyle(.secondary)
            default:
                if site.image == nil {
                    if let text = site.responseText {
                        Text(text).font(.system(size: 12, design: .monospaced)).lineSpacing(4).foregroundStyle(Color(white: 0.16))
                            .padding(.horizontal, 16).padding(.vertical, 14)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .background(Color(red: 0.93, green: 0.95, blue: 0.96))
                    } else { ProgressView().controlSize(.small) }
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if site.isRunning { store.openError(site) } }
        .help(site.isRunning ? "Open" : "")
    }

    private func place(_ error: SiteError) -> String? {
        error.file.map { file in error.line.map { "\(file):\($0)" } ?? file }
    }

    private func status(at now: Date) -> some View {
        let text: String, color: Color
        switch site.state {
        case .starting: (text, color) = ("Starting", .secondary)
        case .up: (text, color) = (site.latency.map { $0 > 0 ? "Up, \($0) ms" : "Up" } ?? "Up", .healthy)
        case .broken: (text, color) = ("Broken " + ago(now), .broken)
        case .notAnswering: (text, color) = ("Stuck " + ago(now), .broken)
        case .stopping: (text, color) = ("Asking it to quit", .secondary)
        case .refusedToStop: (text, color) = ("Still running", .broken)
        case .failedToStart: (text, color) = ("Not running", .broken)
        case .stopped: (text, color) = (site.portHolder.map { "Used by \($0)" } ?? "Port is free", .secondary)
        }
        return Text(text).font(.system(size: 13, weight: .semibold)).foregroundStyle(color).lineLimit(1)
    }

    private func ago(_ now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(site.stateSince) / 60)
        return minutes < 1 ? "just now" : minutes < 60 ? "for \(minutes) min" : "for \(minutes / 60) h"
    }

    @ViewBuilder private var actions: some View {
        switch site.state {
        case .stopped, .failedToStart:
            if site.portHolder == nil, site.command != nil { Pill("Start") { store.start(site) } }
        case .refusedToStop:
            Pill("Keep") { store.keep(site) }
            Pill("Force quit") { store.stop(site, force: true) }
        case .stopping: EmptyView()
        default:
            if case .broken(let error) = site.state, error.file != nil { Pill("Open file") { store.openError(site) } }
            else if site.isRunning { Pill("Open") { store.open(site) } }
            if site.isRunning {
                Button { store.stop(site) } label: {
                    RoundedRectangle(cornerRadius: 2).frame(width: 10, height: 10).frame(width: 30, height: 30).background(.primary.opacity(0.12), in: Circle()).contentShape(Circle())
                }
                .buttonStyle(.plain).help("Stop").accessibilityLabel("Stop \(site.name) on \(String(site.port))")
            }
        }
    }
}

struct Pill: View {
    let title: String, action: () -> Void
    init(_ title: String, action: @escaping () -> Void) { self.title = title; self.action = action }
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .semibold)).padding(.horizontal, 13).frame(height: 30)
                .background(.primary.opacity(0.12), in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct ErrorPane: View {
    let title: String, place: String?, message: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 14, weight: .bold, design: .monospaced)).foregroundStyle(Color(red: 1, green: 0.63, blue: 0.42))
            if let place { Text(place).lineLimit(1).truncationMode(.middle) }
            Text(message).lineLimit(5)
        }
        .font(.system(size: 12, design: .monospaced)).foregroundStyle(Color(red: 1, green: 0.85, blue: 0.76))
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(red: 0.2, green: 0.125, blue: 0.1))
    }
}

extension Color {
    static let healthy = Color(nsColor: NSColor(name: nil) { $0.isDark ? NSColor(red: 0.6, green: 0.83, blue: 1, alpha: 1) : NSColor(red: 0.04, green: 0.31, blue: 0.53, alpha: 1) })
    static let broken = Color(nsColor: NSColor(name: nil) { $0.isDark ? NSColor(red: 1, green: 0.69, blue: 0.52, alpha: 1) : NSColor(red: 0.54, green: 0.17, blue: 0, alpha: 1) })
}
extension NSAppearance { var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua } }

/// Frosted glass that samples the wallpaper behind the window.
struct Glass: ViewModifier {
    var dashed = false
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        content
            .background { Blur().clipShape(shape).opacity(dashed ? 0.75 : 1) }
            .overlay { shape.strokeBorder(.white.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: dashed ? [4, 3] : [])) }
            .shadow(color: .black.opacity(dashed ? 0 : 0.18), radius: 12, y: 6)
    }
}

struct Blur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = 24
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// Sits just above the desktop icons, under every normal window.
final class BoardPanel: NSPanel {
    static let resting = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)

    init(store: Store) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 400, height: 330), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = Self.resting
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        title = "Port Radar board"
        let host = ClickThroughHost(rootView: BoardView(store: store))
        host.sizingOptions = []
        contentView = host
    }

    override var canBecomeKey: Bool { true }

    /// Resizes from the top-left corner, so existing cards stay where they are.
    func fit(cards: Int, columns: Int) {
        let size = Layout.size(cards: cards, columns: columns)
        guard frame.size != size else { return }
        setFrame(NSRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height), display: true)
    }
}

final class ClickThroughHost: NSHostingView<BoardView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
