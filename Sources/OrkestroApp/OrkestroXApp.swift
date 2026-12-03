#if os(macOS)
import AppKit
import OrkestroCore
import SwiftUI

@main
struct OrkestroXApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @State private var model = AppModel.shared

    var body: some Scene {
        Window("Orkestro X", id: "main") {
            MainView()
                .environment(model)
                .frame(minWidth: 760, minHeight: 480)
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .defaultSize(width: 1200, height: 760)
        .commands { AppCommands(model: model) }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            AppModel.shared.start()
            // Ready before the first property sheet opens.
            VpnController.shared.loadServices()
            AppDelegate.hideSystemHelp()
        }
    }

    /// The system Help menu (emptied in AppCommands) is hidden, and macOS's Help search goes to a
    /// menu that is not in the menu bar. Called again when SwiftUI rebuilds the menu (language).
    /// Not checked on a Mac.
    /// Menu bar as in Orkestro: empty menus (the system Format and Help, whose items we removed)
    /// are hidden, and our Help menu (marked with a zero-width space) goes last, after Window.
    /// SwiftUI may rebuild the bar, so this runs again whenever an item is added. Not checked on a Mac.
    @MainActor static func hideSystemHelp() {
        scheduleTidy()
        guard menuObserver == nil, let main = NSApp.mainMenu else { return }
        menuObserver = NotificationCenter.default.addObserver(forName: NSMenu.didAddItemNotification, object: main, queue: .main) { _ in
            MainActor.assumeIsolated { scheduleTidy() }
        }
    }

    @MainActor private static var tidyPending = false

    /// Tidy at the end of this very run loop pass, after SwiftUI has finished rebuilding the bar
    /// and before anything is shown: a pass later, Window and Help were seen swapping places.
    @MainActor static func scheduleTidy() {
        guard !tidyPending else { return }
        tidyPending = true
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, 0) { _, _ in
            MainActor.assumeIsolated {
                tidyPending = false
                tidyMenus()
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    @MainActor private static var menuObserver: NSObjectProtocol?

    @MainActor static func tidyMenus() {
        guard let main = NSApp.mainMenu else { return }
        NSApp.helpMenu = NSMenu(title: "Help")
        for (i, item) in main.items.enumerated() where i > 0 {
            guard let sub = item.submenu, !item.title.contains("\u{200B}") else { continue }
            let real = sub.items.filter { !$0.isSeparatorItem && !$0.isHidden }
            if real.isEmpty && !item.isHidden { item.isHidden = true }
        }
        if let help = main.items.first(where: { $0.title.contains("\u{200B}") }),
           let last = main.items.last(where: { !$0.isHidden }), last !== help {
            main.removeItem(help)
            main.addItem(help)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Ask before quitting with open connections; VPNs are taken down on the way out.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let model = AppModel.shared
            let n = model.openSessionCount
            if n > 0 {
                let alert = NSAlert()
                alert.messageText = L.t("main.quitQuestion", n)
                alert.informativeText = L.t("main.quitDetail")
                alert.addButton(withTitle: L.t("main.quitButton"))
                alert.addButton(withTitle: L.t("common.cancel"))
                if alert.runModal() != .alertFirstButtonReturn { return .terminateCancel }
            }
            Sessions.shared.closeAll()
            Task { @MainActor in
                await VpnController.shared.quit()
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
    }
}
#else
@main
struct OrkestroXApp {
    static func main() {
        print("Orkestro X runs on macOS.")
    }
}
#endif
