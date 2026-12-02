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
        .windowToolbarStyle(.unified(showsTitle: false))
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
        MainActor.assumeIsolated { AppModel.shared.start() }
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
