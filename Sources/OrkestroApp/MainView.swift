#if os(macOS)
import AppKit
import OrkestroCore
import SwiftUI

struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettingsWindow

    var body: some View {
        Group {
            switch model.phase {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .locked:
                UnlockView()
            case .offerCopy:
                CopyOfferView()
            case .error(let text):
                ErrorView(text: text)
            case .ready:
                ReadyView()
            }
        }
        .background(WindowAccessor())
        // The theme for the whole app (Settings, property sheets and menus too), not only
        // this window.
        .onChange(of: model.settings.string("theme"), initial: true) { _, theme in
            switch theme {
            case "light": NSApp.appearance = NSAppearance(named: .aqua)
            case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
            default: NSApp.appearance = nil
            }
        }
        .onAppear {
            let open = openSettingsWindow
            model.openSettingsAction = { open() }
        }
    }

}

/// The window once the connections are open: the system sidebar (as Finder on macOS 26), tab bar,
/// tab content, notifications. Not checked on a Mac.
struct ReadyView: View {
    @Environment(AppModel.self) private var model
    @State private var widthSave: DispatchWorkItem?
    @State private var detailWidth: CGFloat = 600

    var body: some View {
        @Bindable var model = model
        ZStack(alignment: .bottomTrailing) {
            NavigationSplitView(columnVisibility: Binding(
                get: { model.sidebarVisible ? .all : .detailOnly },
                // What the split view shows now; what the user wants is `sidebarWanted`.
                set: { model.sidebarVisible = $0 != .detailOnly }
            )) {
                SidebarView()
                    .navigationSplitViewColumnWidth(min: 220, ideal: CGFloat(model.settings.int("sidebarWidth")), max: 520)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
                        if abs(model.sidebarWidthNow - w) > 0.5 { model.sidebarWidthNow = w }
                        saveWidth(w)
                    }
                    .background(WindowX(trailing: true) { x in if model.sidebarMaxX != x { model.sidebarMaxX = x } })
                    .toolbar(removing: .sidebarToggle)
            } detail: {
                VStack(spacing: 0) {
                    Divider()
                    // The tabs get exactly the room under the toolbar: no tab can make this
                    // column taller than the window.
                    GeometryReader { g in
                        TabContent(size: g.size)
                    }
                    .clipped()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                // The tabs' backgrounds, under the toolbar row over its whole height.
                .background(alignment: .top) {
                    GeometryReader { g in
                        let h = g.safeAreaInsets.top > 1 ? g.safeAreaInsets.top : model.toolbarHeight
                        TabBackdrop(height: h, hidden: moving).offset(y: -h)
                    }
                }
                // The grey of Home behind the toolbar row (the owner's choice).
                .background(DialogColors.page, ignoresSafeAreaEdges: .top)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
                    let moved = abs(w - detailWidth) > 0.5
                    detailWidth = w
                    if moved { stripMoved() }
                }
                .toolbar {
                    // The tab strip (with the VPN indicator at its end) is the detail column's one
                    // toolbar item: the toolbar centres it and handles its clicks. It takes the
                    // column's width minus a margin, and minus the window buttons while the
                    // sidebar is hidden (too wide, macOS would hide it in »).
                    ToolbarItem(placement: .navigation) {
                        let _ = model.layoutTick
                        // While the column's width is changing the strip keeps a margin: the
                        // width arrives a moment late, and a strip too wide for that moment is
                        // hidden in ». The tick's odd bit changes the item's size by a point, so
                        // the toolbar lays it out again and takes it back out of ».
                        TabBarView(width: max(160, detailWidth - stripReserve - (moving ? 60 : 0) - CGFloat(model.layoutTick & 1)))
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
            }
            // 60 pt up: clear of a remote Windows taskbar (40 pt on Windows 10, 48 on 11).
            NotificationStack()
                .padding(.trailing, 12)
                .padding(.bottom, 60)
        }
        // Home hidden while it is the active tab: the last session instead (as in Orkestro).
        .onChange(of: homeHiddenActive, initial: true) { _, hidden in
            if hidden, let last = model.tabs.last(where: { $0.kind != .home }) { model.select(tab: last.id) }
        }
        .sheet(isPresented: Binding(get: { model.editing != nil }, set: { if !$0 { model.cancelEditing() } })) {
            if let n = model.editing {
                if n.isFolder { FolderEditor(node: n) } else { ConnectionEditor(node: n) }
            }
        }
        .sheet(item: $model.trustAsk) { ask in TrustSheet(ask: ask) }
        .sheet(item: $model.credentialAsk) { ask in CredentialSheet(ask: ask) }
        .sheet(item: $model.importFlow) { flow in ImportSheet(flow: flow) }
        .sheet(item: $model.exportFlow) { flow in ExportSheet(flow: flow) }
    }

    private var homeHiddenActive: Bool {
        !model.settings.bool("showHome") && model.activeTabId == "home" && model.tabs.contains { $0.kind != .home }
    }

    @State private var moving = false
    @State private var moveEnd: DispatchWorkItem?

    /// The detail column's width changed (the sidebar's edge is dragged, the window resized).
    private func stripMoved() {
        if !moving { moving = true }
        moveEnd?.cancel()
        let item = DispatchWorkItem {
            MainActor.assumeIsolated {
                moving = false
                AppModel.shared.layoutTick += 1
                // Once more when everything has settled.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    MainActor.assumeIsolated { AppModel.shared.layoutTick += 1 }
                }
            }
        }
        moveEnd = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: item)
    }

    /// What the tab strip leaves free in its row. With the sidebar hidden the window buttons and
    /// the toolbar icons stand in the same row: a strip as wide as the column would not fit
    /// and macOS would hide it in ».
    private var stripReserve: CGFloat {
        if model.sidebarVisible { return 28 }
        // The icons' real width, measured (before the first measurement: 44 a button).
        let n = CGFloat(model.settings.toolbar.filter { OrkestroCore.Settings.allToolbarButtons.contains($0) }.count)
        let icons = model.iconRowNaturalWidth > 0 ? model.iconRowNaturalWidth : n * 44
        return (model.fullScreen ? 28 : 100) + icons + 16
    }

    /// The sidebar width the user dragged to, saved once the drag has stopped.
    private func saveWidth(_ w: CGFloat) {
        let width = Int(w.rounded())
        guard width >= 220, width != model.settings.int("sidebarWidth") else { return }
        widthSave?.cancel()
        let item = DispatchWorkItem { MainActor.assumeIsolated { AppModel.shared.updateSettings { $0.set("sidebarWidth", width) } } }
        widthSave = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: item)
    }
}

/// Every session stays alive while hidden: only the active tab is visible and gets input. Each
/// tab is laid out in exactly the given size, from the top.
struct TabContent: View {
    @Environment(AppModel.self) private var model
    let size: CGSize

    var body: some View {
        ZStack(alignment: .top) {
            ForEach(model.tabs) { tab in
                let active = tab.id == model.activeTabId
                Group {
                    switch tab.kind {
                    // Home hidden (View → Show or hide Home): the screen goes too, as in Orkestro.
                    case .home: if model.settings.bool("showHome") { HomeView() } else { NoTabsView() }
                    case .ssh: TerminalTab(tabId: tab.id)
                    case .rdp: RdpTab(tabId: tab.id)
                    case .files: FilesTab(tabId: tab.id)
                    }
                }
                .frame(width: size.width, height: size.height, alignment: .top)
                .opacity(active ? 1 : 0)
                .allowsHitTesting(active)
                .accessibilityHidden(!active)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
    }
}

/// Home hidden and no connection open (as in Orkestro): an empty page that moves the window.
struct NoTabsView: View {
    var body: some View {
        ZStack {
            WindowDragArea()
            Text(L.t("home.noTabs"))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .allowsHitTesting(false)
        }
    }
}

/// Window setup the SwiftUI scene can't express: frame autosave, no title text.
struct WindowAccessor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async {
            guard let w = v.window else { return }
            w.setFrameAutosaveName("OrkestroXMain")
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isMovableByWindowBackground = false
            w.tabbingMode = .disallowed
            let nc = NotificationCenter.default
            nc.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: w, queue: .main) { _ in
                MainActor.assumeIsolated { AppModel.shared.fullScreen = true }
            }
            nc.addObserver(forName: NSWindow.didExitFullScreenNotification, object: w, queue: .main) { _ in
                MainActor.assumeIsolated { AppModel.shared.fullScreen = false }
            }
            Self.keepSidebar(in: w)
            AppModel.shared.toolbarHeight = max(28, w.frame.height - w.contentLayoutRect.height)
            // After any size change: the sidebar's real state, and the toolbar laid out again
            // (items it hid in » while the window was small came back only with the next redraw).
            final class Pending: @unchecked Sendable { var item: DispatchWorkItem? }
            let pending = Pending()
            let settle: @Sendable (Notification) -> Void = { _ in
                MainActor.assumeIsolated {
                    pending.item?.cancel()
                    let item = DispatchWorkItem {
                        MainActor.assumeIsolated {
                            Self.keepSidebar(in: w)
                            let m = AppModel.shared
                            let th = max(28, w.frame.height - w.contentLayoutRect.height)
                            if m.toolbarHeight != th { m.toolbarHeight = th }
                            // What the split view really shows.
                            if let collapsed = Self.sidebarItem(in: w)?.isCollapsed, m.sidebarVisible == collapsed {
                                m.sidebarVisible = !collapsed
                            }
                            // macOS collapsed the sidebar by itself (the window got smaller with
                            // a remote desktop open): open it again. Only the user's command
                            // hides it.
                            if m.sidebarWanted && !m.sidebarVisible {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                                    MainActor.assumeIsolated {
                                        let m = AppModel.shared
                                        if m.sidebarWanted { m.sidebarVisible = true }
                                        m.layoutTick += 1
                                    }
                                }
                            }
                            m.layoutTick += 1
                            w.toolbar?.validateVisibleItems()
                        }
                    }
                    pending.item = item
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: item)
                }
            }
            nc.addObserver(forName: NSWindow.didResizeNotification, object: w, queue: .main, using: settle)
            nc.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: w, queue: .main, using: settle)
        }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    /// The sidebar's split view item (NavigationSplitView is an NSSplitViewController inside).
    @MainActor static func sidebarItem(in w: NSWindow) -> NSSplitViewItem? {
        func find(_ c: NSViewController?) -> NSSplitViewController? {
            guard let c else { return nil }
            if let s = c as? NSSplitViewController { return s }
            for child in c.children { if let s = find(child) { return s } }
            return nil
        }
        return find(w.contentViewController)?.splitViewItems.first
    }

    /// macOS must not collapse the sidebar by itself while the window shrinks: only the user's
    /// command hides it. (Set by name: the property is not there on every system.)
    @MainActor static func keepSidebar(in w: NSWindow) {
        guard let item = sidebarItem(in: w) else { return }
        if item.responds(to: Selector(("setCanCollapseFromWindowResize:"))) {
            item.setValue(false, forKey: "canCollapseFromWindowResize")
        }
    }
}

struct ErrorView: View {
    let text: String
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 36)).foregroundStyle(.orange)
            Text(text).multilineTextAlignment(.center).frame(maxWidth: 420)
            Button(L.t("common.close")) { NSApp.terminate(nil) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Master password prompt.
struct UnlockView: View {
    @Environment(AppModel.self) private var model
    @State private var password = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        VStack(spacing: 14) {
            AppIconView(size: 72)
            Text(L.t("app.masterPassword")).font(.title2.weight(.semibold))
            SecureField(L.t("prompt.password"), text: $password)
                .textFieldStyle(.roundedBorder)
                .frame(width: 260)
                .onSubmit(unlock)
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            Button(L.t("app.unlock"), action: unlock)
                .keyboardShortcut(.defaultAction)
                .disabled(password.isEmpty || busy)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func unlock() {
        guard !password.isEmpty else { return }
        busy = true
        error = model.unlock(password)
        busy = false
        if error != nil { password = "" }
    }
}

/// First launch: offer to bring the connections over from Orkestro.
struct CopyOfferView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 16) {
            AppIconView(size: 72)
            Text(L.t("copy.title")).font(.title2.weight(.semibold))
            Text(L.t("copy.text")).multilineTextAlignment(.center).frame(maxWidth: 440).foregroundStyle(.secondary)
            HStack {
                Button(L.t("copy.skip")) { model.startEmpty() }
                Button(L.t("copy.button")) { model.copyFromOrkestro() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct AppIconView: View {
    let size: CGFloat
    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .frame(width: size, height: size)
    }
}
#endif
