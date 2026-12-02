#if os(macOS)
import AppKit
import OrkestroCore
import SwiftUI

/// Tabs in the title bar: Home, then a tab per session; free space moves the window. VPN
/// indicator on the right. Tabs are reordered with a drag of their own (not system drag and drop,
/// which the window's drag area takes first); Esc cancels. Not checked on a Mac.
struct TabBarView: View {
    @Environment(AppModel.self) private var model
    /// The tab being dragged and how far it has moved.
    @State private var dragId: String?
    @State private var dragDX: CGFloat = 0
    @State private var dragX: CGFloat = 0
    @State private var frames: [String: CGRect] = [:]
    @State private var escMonitor: Any?

    private var shown: [TabItem] {
        model.tabs.filter { $0.kind != .home || model.settings.bool("showHome") }
    }

    /// Where the dragged tab would go: before this tab, or nil for the end.
    private var target: String? {
        guard let id = dragId else { return nil }
        for t in shown where t.id != id && t.kind != .home {
            if let f = frames[t.id], f.midX > dragX { return t.id }
        }
        return nil
    }

    var body: some View {
        HStack(spacing: 4) {
            if !model.sidebarVisible && !model.fullScreen {
                Spacer().frame(width: 72)
            }
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(shown) { tab in
                        TabChip(tab: tab, dragging: dragId == tab.id, insertBefore: dragId != nil && target == tab.id,
                                onDrag: { v in dragChanged(tab, v) }, onDragEnd: { dragEnded() })
                            .offset(x: dragId == tab.id ? dragDX : 0)
                            .zIndex(dragId == tab.id ? 1 : 0)
                            .background(GeometryReader { g in
                                Color.clear.preference(key: TabFramesKey.self, value: [tab.id: g.frame(in: .named("tabs"))])
                            })
                    }
                    if dragId != nil && target == nil {
                        Capsule().fill(Color.accentColor).frame(width: 2, height: 20)
                    }
                }
                .padding(.horizontal, 6)
                // As high as the strip: a scroll view puts its content at the top, so the tabs
                // sat above the window buttons; this centres them.
                .frame(height: model.toolbarHeight)
                .coordinateSpace(name: "tabs")
                .onPreferenceChange(TabFramesKey.self) { frames = $0 }
            }
            // The strip sits under the window toolbar: without this, macOS insets its content by the
            // toolbar's height and the tabs went out of sight. Only the top: the left side lies
            // next to the sidebar, which floats over the window on macOS 26 (ignoring that inset
            // too slid the tabs under it). Horizontal scrolling only.
            .ignoresSafeArea(.container, edges: .top)
            .scrollBounceBehavior(.basedOnSize, axes: .vertical)
            .scrollIndicators(.never)
            .frame(height: model.toolbarHeight)
            // Free space moves the window.
            WindowDragArea()
                .frame(minWidth: 40, maxWidth: .infinity)
            if model.settings.bool("vpnShowInTabBar") {
                VpnIndicator()
            }
        }
        // The height of the window toolbar (compact or regular): the tabs line up with the window buttons.
        .frame(height: model.toolbarHeight)
        .onChange(of: model.settings.bool("showHome")) { _, show in
            if !show && model.activeTabId == "home", let first = model.tabs.first(where: { $0.kind != .home }) {
                model.select(tab: first.id)
            }
        }
    }

    private func dragChanged(_ tab: TabItem, _ v: DragGesture.Value) {
        if dragId == nil {
            dragId = tab.id
            model.select(tab: tab.id)
            // Esc puts the tab back.
            escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
                guard e.keyCode == 53 else { return e }
                MainActor.assumeIsolated { cancelDrag() }
                return nil
            }
        }
        guard dragId == tab.id else { return }
        dragDX = v.translation.width
        dragX = v.location.x
    }

    private func dragEnded() {
        guard let id = dragId else { return }
        model.moveTab(id, before: target)
        cancelDrag()
    }

    private func cancelDrag() {
        dragId = nil
        dragDX = 0
        if let m = escMonitor { NSEvent.removeMonitor(m) }
        escMonitor = nil
    }
}

struct TabFramesKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// A tab as in Orkestro (.tab-chip): a rounded chip on a faint background with a thin border;
/// the active one tinted with the accent colour, underlined and a bit bolder; a closed session
/// dimmed. On hover the close button takes the icon's place on the left.
struct TabChip: View {
    @Environment(AppModel.self) private var model
    let tab: TabItem
    var dragging = false
    var insertBefore = false
    var onDrag: (DragGesture.Value) -> Void = { _ in }
    var onDragEnd: () -> Void = {}
    @State private var hover = false

    var body: some View {
        let active = model.activeTabId == tab.id
        let closed = Sessions.shared.status(tab.id) == .closed && tab.kind != .home
        let shape = RoundedRectangle(cornerRadius: 6)
        HStack(spacing: 6) {
            ZStack {
                if tab.kind != .home && hover {
                    Button { model.close(tab: tab.id) } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                            .frame(width: 16, height: 16)
                            .background(RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.08)))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L.t("tabs.close"))
                } else {
                    icon.font(.system(size: 13))
                }
            }
            .frame(width: 16, height: 16)
            Text(tab.kind == .home ? L.t("tabs.home") : tab.title)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.system(size: 12, weight: active ? .medium : .regular))
        .foregroundStyle(Color.primary)
        .padding(.horizontal, 9)
        .frame(height: 26)
        .frame(maxWidth: 200)
        .background(shape.fill(active ? Color.accentColor.opacity(0.15) : Color.primary.opacity(hover ? 0.10 : 0.05)))
        // Active: a 2 pt accent line along the bottom, inside the rounded shape.
        .overlay(alignment: .bottom) {
            if active { Rectangle().fill(Color.accentColor).frame(height: 2) }
        }
        .clipShape(shape)
        // A 1 pt mid-grey outline (the owner's choice).
        .overlay(shape.strokeBorder(DialogColors.tabBorder, lineWidth: 1))
        .overlay(alignment: .leading) {
            if insertBefore { Capsule().fill(Color.accentColor).frame(width: 2).padding(.vertical, 3).offset(x: -4) }
        }
        .shadow(color: .black.opacity(dragging ? 0.2 : 0), radius: 4)
        .opacity(closed ? 0.5 : dragging ? 0.8 : 1)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { model.select(tab: tab.id) }
        // Home stays first: it can't be dragged.
        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("tabs"))
                    .onChanged { onDrag($0) }
                    .onEnded { _ in onDragEnd() },
                 including: tab.kind == .home ? .subviews : .all)
        .contextMenu { if tab.kind != .home { TabMenu(tab: tab) } }
        .help(tab.kind == .home ? L.t("tabs.home") : tab.title)
    }

    @ViewBuilder private var icon: some View {
        switch tab.kind {
        case .home: Image(systemName: "house")
        case .ssh: Image(systemName: "apple.terminal")
        case .rdp: Image(systemName: "display")
        case .files: Image(systemName: "externaldrive.connected.to.line.below")
        }
    }
}

/// Right-click on a tab (doesn't switch to it), in Orkestro's order.
struct TabMenu: View {
    @Environment(AppModel.self) private var model
    let tab: TabItem

    var body: some View {
        if let nid = tab.nodeId {
            let n = model.node(nid)
            Button(L.t("tabs.copyUsername")) { model.copyUser(nid) }
                .disabled(n?.username.isEmpty ?? true)
            Button(L.t("tabs.copyPassword")) { model.copyPassword(nid) }
                .disabled(n?.password == nil)
            Divider()
        }
        Button(L.t("tabs.reconnect")) { Sessions.shared.reconnect(tab.id) }
        if tab.kind == .rdp {
            Button(L.t("tabs.info")) { Sessions.shared.showInfo(tab.id) }
        }
        if tab.kind == .ssh, let nid = tab.nodeId {
            Button(L.t("tabs.openSftp")) { model.openSftp(for: nid) }
        }
        Divider()
        Button(L.t("tabs.close")) { model.close(tab: tab.id) }
    }
}

struct VpnChip: View {
    let name: String
    @State private var anchor = MenuAnchor.Box()

    var body: some View {
        // A real menu, dropping down under the chip: nothing preselected, the item lit blue
        // under the pointer.
        Button { VpnMenu.show(name, under: anchor.view) } label: {
            HStack(spacing: 5) {
                Circle().fill(Color.green).frame(width: 7, height: 7)
                Text(name.vpnShown).font(.system(size: 11)).lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .background(MenuAnchor(box: anchor))
        .help(L.t("tabs.vpnTitle", name.vpnShown))
    }
}

/// An invisible view behind a control, so a menu can drop down from it.
struct MenuAnchor: NSViewRepresentable {
    final class Box { weak var view: NSView? }
    let box: Box

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        box.view = v
        return v
    }

    func updateNSView(_ v: NSView, context: Context) { box.view = v }
}

/// The system menu with "Disconnect …", under the chip, its right edge at the chip's.
@MainActor
enum VpnMenu {
    final class Action: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func fire() { run() }
    }

    static func show(_ name: String, under view: NSView?) {
        let menu = NSMenu()
        let action = Action { VpnController.shared.disconnect(name) }
        let item = NSMenuItem(title: L.t("tabs.vpnDisconnect", name.vpnShown), action: #selector(Action.fire), keyEquivalent: "")
        item.target = action
        item.representedObject = action
        menu.addItem(item)
        guard let v = view, v.window != nil else {
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            return
        }
        let x = v.bounds.maxX - menu.size.width
        let y = v.isFlipped ? v.bounds.maxY + 4 : v.bounds.minY - 4
        menu.popUp(positioning: nil, at: NSPoint(x: x, y: y), in: v)
    }
}

/// Connected VPNs (whoever connected them); a click offers to disconnect.
struct VpnIndicator: View {
    @Environment(AppModel.self) private var model
    let vpn = VpnController.shared

    var body: some View {
        HStack(spacing: 4) {
            ForEach(vpn.connected, id: \.self) { name in VpnChip(name: name) }
        }
        .padding(.trailing, 10)
    }
}
#endif
