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
        // Rebuilt when the language changes (the titles below are read from L).
        let _ = model.uiLanguage
        // Settings first (ТЗ 2.1), then Check for Updates; About is in the Help menu.
        CommandGroup(replacing: .appInfo) {}
        CommandGroup(after: .appSettings) {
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
        // Edit as in Orkestro: Undo/Redo, Cut/Copy/Paste/Select All, Find, Rename/Delete — without the
        // system's extra items (Paste and Match Style, its own Delete, the Find and Spelling submenus).
        CommandGroup(replacing: .pasteboard) {
            Button(L.t("menu.cut")) { NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil) }
                .keyboardShortcut("x", modifiers: .command)
            Button(L.t("menu.copy")) { NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil) }
                .keyboardShortcut("c", modifiers: .command)
            Button(L.t("menu.paste")) { NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil) }
                .keyboardShortcut("v", modifiers: .command)
            Button(L.t("menu.selectAll")) { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) }
                .keyboardShortcut("a", modifiers: .command)
        }
        CommandGroup(replacing: .textEditing) {}
        CommandGroup(replacing: .textFormatting) {}
        CommandGroup(replacing: .toolbar) {}
        CommandGroup(after: .pasteboard) {
            Divider()
            Button(L.t("menu.find")) { model.find() }
                .keyboardShortcut("f", modifiers: .command)
            Divider()
            Button(L.t("menu.rename")) { if let id = model.selectedId { model.renamingId = id } }
                .disabled(model.selectedId == nil)
            Button(L.t("menu.delete")) { if let id = model.selectedId { model.delete(id) } }
                .disabled(model.selectedId == nil)
        }
        CommandGroup(before: .sidebar) {
            Button(L.t("menu.toggleSidebar")) { model.toggleSidebar() }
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
        // Help: macOS's own menu, which macOS keeps last, after Window (the owner's choice, 3.12;
        // it has macOS's search field). Our own Help menu had to be moved there after every
        // rebuild of the menu bar, and Window and Help were seen swapping places.
        CommandGroup(replacing: .help) {
            Button(L.t("menu.about")) { model.showAbout() }
            Button(L.t("menu.github")) { NSWorkspace.shared.open(Updates.repoURL) }
            Divider()
            Button(L.t("menu.showLog")) { Log.shared.reveal() }
        }
    }
}
#endif
