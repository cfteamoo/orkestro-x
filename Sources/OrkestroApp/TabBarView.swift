#if os(macOS)
import AppKit
import OrkestroCore
import SwiftUI

/// Tabs in the title bar: Home, then a tab per session; free space moves the window and takes a
/// dragged tab to the end. VPN indicator on the right. Not checked on a Mac.
struct TabBarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 4) {
            if !model.sidebarVisible && !model.fullScreen {
                Spacer().frame(width: 72)
            }
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(model.tabs) { tab in
                        if tab.kind != .home || model.settings.bool("showHome") {
                            TabChip(tab: tab)
                        }
                    }
                }
                .padding(.horizontal, 6)
            }
            .scrollIndicators(.never)
            .fixedSize(horizontal: false, vertical: true)
            // Free space: moves the window; a tab dropped here goes to the end.
            WindowDragArea()
                .frame(minWidth: 40, maxWidth: .infinity)
                .dropDestination(for: TabDrag.self) { items, _ in
                    guard let t = items.first else { return false }
                    model.moveTab(t.id, before: nil)
                    return true
                }
            if model.settings.bool("vpnShowInTabBar") {
                VpnIndicator()
            }
        }
        .frame(height: 38)
        .background(WindowDragArea())
        .onChange(of: model.settings.bool("showHome")) { _, show in
            if !show && model.activeTabId == "home", let first = model.tabs.first(where: { $0.kind != .home }) {
                model.select(tab: first.id)
            }
        }
    }
}

/// What a dragged tab carries.
struct TabDrag: Codable, Transferable {
    var id: String
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .data)
    }
}

struct TabChip: View {
    @Environment(AppModel.self) private var model
    let tab: TabItem
    @State private var hover = false
    @State private var dropBefore = false

    var body: some View {
        let active = model.activeTabId == tab.id
        let status = Sessions.shared.status(tab.id)
        HStack(spacing: 6) {
            icon
                .font(.system(size: 12))
                .foregroundStyle(statusColor(status))
            if tab.kind == .home {
                Text(L.t("tabs.home")).lineLimit(1)
            } else {
                Text(tab.title).lineLimit(1).truncationMode(.middle)
                Button { model.close(tab: tab.id) } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .opacity(hover || active ? 1 : 0)
                .help(L.t("tabs.close"))
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 10)
        .frame(height: 26)
        .frame(maxWidth: 220)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(active ? Color(nsColor: .controlBackgroundColor) : (hover ? Color.primary.opacity(0.06) : .clear))
                .shadow(color: .black.opacity(active ? 0.12 : 0), radius: 1, y: 0.5)
        )
        .overlay(alignment: .leading) {
            if dropBefore { Rectangle().fill(Color.accentColor).frame(width: 2).offset(x: -3) }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { model.select(tab: tab.id) }
        .draggable(TabDrag(id: tab.id)) { Text(tab.kind == .home ? L.t("tabs.home") : tab.title).padding(6) }
        .dropDestination(for: TabDrag.self) { items, _ in
            guard let t = items.first, t.id != tab.id else { return false }
            model.moveTab(t.id, before: tab.id)
            return true
        } isTargeted: { dropBefore = $0 && tab.kind != .home }
        .contextMenu { if tab.kind != .home { TabMenu(tab: tab) } }
    }

    @ViewBuilder private var icon: some View {
        switch tab.kind {
        case .home: Image(systemName: "house")
        case .ssh: Image(systemName: "apple.terminal")
        case .rdp: Image(systemName: "display")
        case .files: Image(systemName: "externaldrive.connected.to.line.below")
        }
    }

    private func statusColor(_ s: SessionStatus) -> Color {
        switch s {
        case .ready: return .green
        case .connecting: return .orange
        case .error: return .red
        case .closed: return .secondary
        }
    }
}

/// Right-click on a tab (doesn't switch to it).
struct TabMenu: View {
    @Environment(AppModel.self) private var model
    let tab: TabItem

    var body: some View {
        Button(L.t("tabs.reconnect")) { Sessions.shared.reconnect(tab.id) }
        if let nid = tab.nodeId {
            Button(L.t("tabs.copyUsername")) { model.copyUser(nid) }
            Button(L.t("tabs.copyPassword")) { model.copyPassword(nid) }
            if tab.kind == .ssh {
                Button(L.t("tabs.openSftp")) { model.openSftp(for: nid) }
            }
            if tab.kind == .rdp {
                Button(L.t("tabs.info")) { Sessions.shared.showInfo(tab.id) }
            }
        }
        Divider()
        Button(L.t("tabs.close")) { model.close(tab: tab.id) }
    }
}

/// Connected VPNs (whoever connected them); a click offers to disconnect.
struct VpnIndicator: View {
    @Environment(AppModel.self) private var model
    let vpn = VpnController.shared

    var body: some View {
        HStack(spacing: 4) {
            ForEach(vpn.connected, id: \.self) { name in
                Menu {
                    Button(L.t("tabs.vpnDisconnect", name)) { vpn.disconnect(name) }
                } label: {
                    HStack(spacing: 4) {
                        Circle().fill(Color.green).frame(width: 7, height: 7)
                        Text(name).font(.system(size: 11)).lineLimit(1)
                    }
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(L.t("tabs.vpnTitle", name))
            }
        }
        .padding(.trailing, 10)
    }
}
#endif
