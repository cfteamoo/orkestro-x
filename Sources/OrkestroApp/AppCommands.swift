#if os(macOS)
import AppKit
import OrkestroCore
import SwiftUI

/// The menu bar. Standard items (Edit, Window) come from the system and follow the app language
/// (AppleLanguages). Not checked on a Mac.
struct AppCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button(L.t("menu.checkUpdates")) { Updates.shared.check(silent: false) }
        }
        CommandGroup(replacing: .newItem) {
            Menu(L.t("tree.add")) {
                Button(L.t("tree.addFolder")) { model.newItem(.folder) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Divider()
                Button(L.t("tree.addRdp")) { model.newItem(.rdp) }
                    .keyboardShortcut("n", modifiers: .command)
                Button(L.t("tree.addSsh")) { model.newItem(.ssh) }
                    .keyboardShortcut("n", modifiers: [.command, .option])
                Button(L.t("tree.addFtp")) { model.newItem(.ftp) }
            }
            Divider()
            Button(L.t("menu.importAny")) { ImportExport.shared.importFile() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
            Button(L.t("menu.exportRdm")) { ImportExport.shared.export(format: .rdm, folderIds: nil) }
            Button(L.t("menu.exportShare")) { ImportExport.shared.export(format: .share, folderIds: nil) }
        }
        CommandGroup(replacing: .saveItem) {
            Button(L.t("menu.closeTab")) { model.closeActiveTab() }
                .keyboardShortcut("w", modifiers: .command)
            Button(L.t("menu.closeWindow")) { NSApp.keyWindow?.performClose(nil) }
                .keyboardShortcut("w", modifiers: [.command, .shift])
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button(L.t("menu.find")) { model.focusSearch += 1 }
                .keyboardShortcut("f", modifiers: .command)
            Button(L.t("menu.rename")) { if let id = model.selectedId { model.renamingId = id } }
                .disabled(model.selectedId == nil)
            Button(L.t("menu.delete")) { if let id = model.selectedId { model.delete(id) } }
                .disabled(model.selectedId == nil)
        }
        CommandGroup(before: .sidebar) {
            Button(L.t("menu.toggleSidebar")) { model.sidebarVisible.toggle() }
                .keyboardShortcut("s", modifiers: [.command, .control])
            Button(L.t("menu.toggleHome")) { model.updateSettings { $0.set("showHome", !$0.bool("showHome")) } }
                .keyboardShortcut("h", modifiers: [.command, .control])
            Divider()
            Button(L.t("menu.fontBigger")) { model.terminalFont(+1) }
                .keyboardShortcut("=", modifiers: .command)
            Button(L.t("menu.fontSmaller")) { model.terminalFont(-1) }
                .keyboardShortcut("-", modifiers: .command)
            Button(L.t("menu.fontReset")) { model.terminalFont(0) }
                .keyboardShortcut("0", modifiers: .command)
            Divider()
        }
        CommandMenu(L.t("menu.tools")) {
            Button(L.t("menu.sendCad")) { Sessions.shared.sendCtrlAltDel() }
        }
        CommandGroup(replacing: .help) {
            Button(L.t("menu.about")) { model.showAbout() }
            Button(L.t("menu.github")) { NSWorkspace.shared.open(Updates.repoURL) }
            Button(L.t("menu.showLog")) { Log.shared.reveal() }
        }
    }
}
#endif
