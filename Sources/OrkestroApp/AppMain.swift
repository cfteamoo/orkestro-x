#if os(macOS)
import AppKit
import OrkestroCore
import SwiftUI

/// The app runs on AppKit's own life cycle: the menu bar (MenuBar), the main window and the
/// Settings window are ours, built in AppKit with SwiftUI inside, as Orkestro builds its own menu.
/// With SwiftUI's App and Commands, SwiftUI and macOS assembled the menu bar between them: hidden
/// system items, an empty Format menu, Help moved around, a stray separator at the top of View.
/// Not checked on a Mac.
@main
enum AppMain {
    @MainActor static func main() {
        // The menu bar is built before the vault is read: the language this app saved for macOS
        // last time (AppleLanguages, written by applyLanguage) names our menus from the start.
        // Only our own domain: the system-wide list is not the app's choice.
        if let id = Bundle.main.bundleIdentifier,
           let saved = UserDefaults.standard.persistentDomain(forName: id)?["AppleLanguages"] as? [String],
           let first = saved.first, let lang = Lang(rawValue: String(first.prefix(2))) {
            L.lang = lang
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // What macOS would add to our menus by itself: the window tab items in View, Dictation and
        // Emoji & Symbols in Edit. Off before the menu bar is set.
        NSWindow.allowsAutomaticWindowTabbing = false
        UserDefaults.standard.register(defaults: [
            "NSDisabledDictationMenuItem": true,
            "NSDisabledCharacterPaletteMenuItem": true,
        ])
        MenuBar.install()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A connection that has gone away must be an error, not a signal that ends the app.
        ProcessSignals.ignoreBrokenPipe()
        // Which version wrote what follows in the log.
        Log.shared.info("Orkestro \(AppModel.shared.version) started, macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        // Sleep and wake go into the log: what happens to open connections afterwards can then
        // be told apart by time.
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            Log.shared.info("the Mac goes to sleep")
        }
        workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Log.shared.info("the Mac woke up")
            // Half a minute later the network is there again.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(30))
                AppModel.shared.hourly()
            }
        }
        // RDP tabs that nobody can see get no picture (RdpSession.checkVisibility).
        for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { RdpSession.visibilityChanged() }
            }
        }
        // The properties opened from a row's icon give the keyboard back to the tab.
        NotificationCenter.default.addObserver(forName: NSWindow.didEndSheetNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppModel.shared.sheetClosed() }
        }
        // The app may stay open for weeks: backups and the update check don't wait for a start.
        let hourly = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { _ in
            MainActor.assumeIsolated { AppModel.shared.hourly() }
        }
        hourly.tolerance = 10 * 60
        AppModel.shared.start()
        // Ready before the first property sheet opens.
        VpnController.shared.loadServices()
        MainWindow.shared.show()
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// A click on the Dock icon brings the window back (minimized: AppKit restores it).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, MainWindow.shared.window?.isMiniaturized != true { MainWindow.shared.show() }
        return true
    }

    /// Ask before quitting with open connections; VPNs are taken down on the way out.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let model = AppModel.shared
        let n = model.openSessionCount
        if n > 0 {
            let alert = NSAlert()
            alert.messageText = L.t("main.quitQuestion", n)
            // File tabs with something to lose say what (a running transfer, a save not sent).
            let warnings = Sessions.shared.files.values.compactMap { s in
                s.closeWarning.map { L.t("main.quitTab", s.state.node.name) + "\n" + $0 }
            }
            alert.informativeText = ([L.t("main.quitDetail")] + warnings).joined(separator: "\n\n")
            alert.addButton(withTitle: L.t("main.quitButton"))
            alert.addButton(withTitle: L.t("common.cancel"))
            if alert.runModal() != .alertFirstButtonReturn {
                Updates.shared.quitCancelled()
                return .terminateCancel
            }
        }
        Sessions.shared.closeAll()
        // A password copied from the tree doesn't outlive the app on the clipboard.
        model.clearCopiedPassword()
        Task { @MainActor in
            await VpnController.shared.quit()
            // An update that is ready takes this app's place once it has quit.
            Updates.shared.runPendingSwap()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

/// The main window: SwiftUI's MainView in an AppKit window with a transparent title bar, a full
/// size content view and a compact toolbar. The toolbar holds only a flexible space: it keeps the
/// title bar row's height; the icons and the tabs are WindowStrip, a title bar accessory.
@MainActor
final class MainWindow: NSObject, NSToolbarDelegate {
    static let shared = MainWindow()
    private(set) var window: NSWindow?
    /// The window's toolbar; taken away in the compact tab size (it alone keeps the row 40 pt).
    private var toolbar: NSToolbar?

    func show() {
        if window == nil {
            window = make()
            applyTabSize()
        }
        window?.makeKeyAndOrderFront(nil)
    }

    /// Settings → Appearance → Tabs → Size. Normal: the compact toolbar of macOS keeps the title
    /// bar row 40 pt tall. Compact: no toolbar, so the row is a plain title bar. Either way the
    /// icons and tabs are a title bar accessory (StripAccessory), which takes the row's height.
    func applyTabSize() {
        guard let w = window, let tb = toolbar else { return }
        let compact = AppModel.shared.compactTabs
        if compact {
            if w.toolbar != nil { w.toolbar = nil }
        } else if w.toolbar == nil {
            w.toolbar = tb
            w.toolbarStyle = .unifiedCompact
        }
    }

    private func make() -> NSWindow {
        let host = NSHostingController(rootView: AnyView(MainView().environment(AppModel.shared)))
        // The window's size is ours; SwiftUI's toolbars and title are not bridged into it.
        host.sizingOptions = []
        host.sceneBridgingOptions = []
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 760),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.contentViewController = host
        w.title = "Orkestro"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.tabbingMode = .disallowed
        w.isReleasedWhenClosed = false
        w.contentMinSize = NSSize(width: 760, height: 480)
        let tb = NSToolbar(identifier: "OrkestroMain")
        tb.delegate = self
        tb.allowsUserCustomization = false
        tb.displayMode = .iconOnly
        toolbar = tb
        w.toolbar = tb
        w.toolbarStyle = .unifiedCompact
        w.setContentSize(NSSize(width: 1200, height: 760))
        if !w.setFrameUsingName("OrkestroMain") { w.center() }
        w.setFrameAutosaveName("OrkestroMain")
        return w
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace] }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace] }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        nil
    }
}

/// The Settings window (⌘,): one toolbar tab per section, as macOS settings windows look.
@MainActor
final class SettingsWindow {
    static let shared = SettingsWindow()
    private var window: NSWindow?
    private var tabs: NSTabViewController?

    private struct Section {
        let key: String
        let icon: String
        let view: () -> AnyView
    }

    private let sections: [Section] = [
        Section(key: "settings.sections.general", icon: "gearshape") { AnyView(GeneralSettings()) },
        Section(key: "settings.sections.appearance", icon: "paintpalette") { AnyView(ListSettings()) },
        Section(key: "settings.sections.rdp", icon: "display") { AnyView(RdpSettings()) },
        Section(key: "settings.sections.terminal", icon: "apple.terminal") { AnyView(TerminalSettings()) },
        Section(key: "settings.sections.files", icon: "externaldrive.connected.to.line.below") { AnyView(FilesSettings()) },
        Section(key: "settings.sections.vpn", icon: "network.badge.shield.half.filled") { AnyView(VpnSettings()) },
        Section(key: "settings.sections.notifications", icon: "bell") { AnyView(NotificationSettings()) },
        Section(key: "settings.sections.security", icon: "lock") { AnyView(SecuritySettings()) },
    ]

    func show() {
        if window == nil { make() }
        relabel()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// Tab names and the window title in the current language.
    func relabel() {
        guard let tabs else { return }
        for (i, s) in sections.enumerated() where i < tabs.tabViewItems.count {
            tabs.tabViewItems[i].label = L.t(s.key)
            tabs.tabViewItems[i].viewController?.title = L.t(s.key)
        }
        let sel = max(0, min(tabs.selectedTabViewItemIndex, sections.count - 1))
        window?.title = L.t(sections[sel].key)
    }

    private func make() {
        let tc = NSTabViewController()
        tc.tabStyle = .toolbar
        for s in sections {
            let host = NSHostingController(rootView: AnyView(s.view().environment(AppModel.shared).frame(width: 620, height: 560)))
            host.sizingOptions = .preferredContentSize
            host.sceneBridgingOptions = []
            host.title = L.t(s.key)
            let item = NSTabViewItem(viewController: host)
            item.identifier = s.key
            item.label = L.t(s.key)
            item.image = NSImage(systemSymbolName: s.icon, accessibilityDescription: nil)
            tc.addTabViewItem(item)
        }
        let w = NSWindow(contentViewController: tc)
        w.styleMask = [.titled, .closable]
        w.toolbarStyle = .preference
        w.tabbingMode = .disallowed
        w.isReleasedWhenClosed = false
        w.center()
        tabs = tc
        window = w
    }
}

/// Opens the Settings window.
@MainActor
func openSettings() {
    SettingsWindow.shared.show()
}
#else
@main
struct AppMain {
    static func main() {
        print("Orkestro runs on macOS.")
    }
}
#endif
