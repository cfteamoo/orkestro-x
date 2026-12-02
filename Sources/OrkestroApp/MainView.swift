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
        .preferredColorScheme(colorScheme)
        .onAppear {
            let open = openSettingsWindow
            model.openSettingsAction = { open() }
        }
    }

    private var colorScheme: ColorScheme? {
        switch model.settings.string("theme") {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
}

/// The window once the connections are open: the system sidebar (as Finder on macOS 26), tab bar,
/// tab content, notifications. Not checked on a Mac.
struct ReadyView: View {
    @Environment(AppModel.self) private var model
    @State private var widthSave: DispatchWorkItem?
    @State private var detailWidth: CGFloat = 600
    @State private var vpnWidth: CGFloat = 0

    var body: some View {
        @Bindable var model = model
        ZStack(alignment: .bottomTrailing) {
            NavigationSplitView(columnVisibility: Binding(
                get: { model.sidebarVisible ? .all : .detailOnly },
                set: { model.sidebarVisible = $0 != .detailOnly }
            )) {
                SidebarView()
                    .navigationSplitViewColumnWidth(min: 220, ideal: CGFloat(model.settings.int("sidebarWidth")), max: 520)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { saveWidth($0) }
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
                // The grey of Home behind the toolbar row (the owner's choice).
                .background(DialogColors.page, ignoresSafeAreaEdges: .top)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { detailWidth = $0 }
                .toolbar {
                    // The tabs and the VPN indicator are the detail column's toolbar items: the
                    // toolbar centres them and handles their clicks. The strip takes the column's
                    // width minus the VPN item and a margin (too wide, macOS would hide it in »).
                    ToolbarItem(placement: .navigation) {
                        TabBarView(width: max(120, detailWidth - vpnWidth - 56))
                    }
                    .sharedBackgroundVisibility(.hidden)
                    ToolbarItem(placement: .primaryAction) {
                        VpnIndicator()
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { vpnWidth = $0 }
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
            }
            // 60 pt up: clear of a remote Windows taskbar (40 pt on Windows 10, 48 on 11).
            NotificationStack()
                .padding(.trailing, 12)
                .padding(.bottom, 60)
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
                    case .home: HomeView()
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
        }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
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
