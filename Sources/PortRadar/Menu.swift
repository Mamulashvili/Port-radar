import ServiceManagement
import SwiftUI

struct MenuView: View {
    @ObservedObject var store: Store
    let bringForward: () -> Void
    @AppStorage("columns") private var columns = 3
    @State private var showsOthers = false
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Your desktop board").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button("Bring forward", action: bringForward)
            }
            .padding(14)
            Divider()
            ScrollView {
                VStack(spacing: 2) {
                    if store.sites.isEmpty {
                        Text("All quiet on localhost").foregroundStyle(.secondary).padding(.vertical, 22)
                    }
                    ForEach(store.sites) { MenuRow(site: $0, store: store) }
                    if !store.others.isEmpty {
                        DisclosureGroup("\(store.others.count) other ports in use", isExpanded: $showsOthers) {
                            ForEach(store.others) { item in
                                HStack(spacing: 12) {
                                    Text(String(item.port)).font(.system(size: 13, weight: .semibold, design: .monospaced)).frame(width: 52, alignment: .leading)
                                    Text(item.name).foregroundStyle(.secondary).lineLimit(1)
                                    Spacer()
                                }
                                .padding(.vertical, 2)
                            }
                        }
                        .padding(8)
                    }
                }
                .padding(8)
            }
            .frame(maxHeight: 380)
            Divider()
            HStack {
                Picker("Columns", selection: $columns) { ForEach(1...4, id: \.self) { Text(String($0)).tag($0) } }.fixedSize()
                Spacer()
                Toggle("Open at login", isOn: $opensAtLogin)
                    .onChange(of: opensAtLogin) { _, on in
                        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch {}
                        opensAtLogin = SMAppService.mainApp.status == .enabled
                    }
            }
            .padding(.horizontal, 14).padding(.top, 10)
            Button("Quit Port Radar") { NSApp.terminate(nil) }.padding(14)
        }
        .frame(width: 370)
    }
}

struct MenuRow: View {
    @ObservedObject var site: Site
    let store: Store
    var body: some View {
        HStack(spacing: 12) {
            Text(String(site.port)).font(.system(size: 14, weight: .semibold, design: .monospaced)).frame(width: 52, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(site.name).fontWeight(.semibold)
                Text(summary).font(.system(size: 12)).foregroundStyle(site.isBroken ? Color.broken : .secondary)
            }
            .lineLimit(1)
            Spacer()
            Button(site.hidden ? "Show" : "Hide") { store.toggleHidden(site) }
        }
        .padding(8)
    }
    private var summary: String {
        let status = switch site.state {
        case .broken(let error): error.title
        case .notAnswering: "Not answering"
        case .stopped: "Stopped"
        case .failedToStart: "Didn't start"
        case .starting: "Starting"
        case .stopping, .refusedToStop: "Stopping"
        case .up: "Up"
        }
        return site.branch.map { "\($0), \(status.lowercased())" } ?? status
    }
}
