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
            AppDelegate.hideSystemHelp()
        }
    }

    /// The system Help menu (emptied in AppCommands) is hidden, and macOS's Help search goes to a
    /// menu that is not in the menu bar. Called again when SwiftUI rebuilds the menu (language).
    /// Not checked on a Mac.
    @MainActor static func hideSystemHelp() {
        DispatchQueue.main.async {
            guard let main = NSApp.mainMenu else { return }
            NSApp.helpMenu = NSMenu(title: "Help")
            for item in main.items {
                guard let sub = item.submenu, !item.title.contains("\u{200B}") else { continue }
                let real = sub.items.filter { !$0.isSeparatorItem && !$0.isHidden }
                let looksHelp = item.title == "Help" || item.title == "Справка" || item.title == L.t("menu.help")
                if looksHelp && real.isEmpty { item.isHidden = true }
            }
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
