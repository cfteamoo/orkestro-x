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

/// The window once the connections are open: sidebar, tab bar, tab content, notifications.
struct ReadyView: View {
    @Environment(AppModel.self) private var model
    @State private var dragStartWidth: CGFloat?

    var body: some View {
        @Bindable var model = model
        ZStack(alignment: .bottomTrailing) {
            HStack(spacing: 0) {
                if model.sidebarVisible {
                    // A floating Liquid Glass panel, as macOS 26 sidebars; no dividing line.
                    SidebarView()
                        .frame(width: CGFloat(model.settings.int("sidebarWidth")))
                        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(alignment: .trailing) { resizeHandle.offset(x: 6) }
                        .padding(.leading, 6)
                        .padding(.vertical, 6)
                        .padding(.trailing, 2)
                }
                VStack(spacing: 0) {
                    TabBarView()
                    Divider()
                    TabContent()
                }
            }
            NotificationStack()
                .padding(.trailing, 12)
                .padding(.bottom, 16)
        }
        .ignoresSafeArea(.container, edges: .top)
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

    /// Invisible strip at the panel's edge that changes the sidebar width (220–520 px).
    private var resizeHandle: some View {
        Color.clear
            .frame(width: 1)
            .overlay(
                Color.clear
                    .frame(width: 8)
                    .contentShape(Rectangle())
                    .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                    .gesture(
                        DragGesture(minimumDistance: 1)
                            .onChanged { v in
                                let start = dragStartWidth ?? CGFloat(model.settings.int("sidebarWidth"))
                                dragStartWidth = start
                                let w = Int(min(max(start + v.translation.width, 220), 520))
                                model.settings.set("sidebarWidth", w)
                            }
                            .onEnded { _ in
                                dragStartWidth = nil
                                model.save()
                            }
                    )
            )
    }
}

/// Every session stays alive while hidden: only the active tab is visible and gets input.
struct TabContent: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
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
                .opacity(active ? 1 : 0)
                .allowsHitTesting(active)
                .accessibilityHidden(!active)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
