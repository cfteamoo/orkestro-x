#if os(macOS)
import AppKit
import OrkestroCore

/// The whole menu bar, built here item by item (as Orkestro builds its own menu): every menu,
/// item and separator is ours. macOS adds only what it adds to every app (the window list and
/// tiling items in Window, the search field in Help). Rebuilt when the language changes.
/// Not checked on a Mac.
@MainActor
enum MenuBar {
    static func install() {
        let main = NSMenu()
        main.addItem(sub("Orkestro X", app()))
        main.addItem(sub(L.t("menu.file"), file()))
        main.addItem(sub(L.t("menu.edit"), edit()))
        main.addItem(sub(L.t("menu.view"), view()))
        main.addItem(sub(L.t("menu.tools"), tools()))
        let window = window()
        main.addItem(sub(L.t("menu.window"), window))
        let help = help()
        main.addItem(sub(L.t("menu.help"), help))
        NSApp.mainMenu = main
        NSApp.windowsMenu = window
        NSApp.helpMenu = help
    }

    // MARK: menus

    private static func app() -> NSMenu {
        let model = AppModel.shared
        let m = NSMenu(title: "Orkestro X")
        // As in every Mac app (the owner's wish, 0.82): About, then Settings with Check for Updates.
        m.addItem(item(L.t("menu.about")) { model.showAbout() })
        m.addItem(.separator())
        m.addItem(item(L.t("menu.settings"), ",") { openSettings() })
        m.addItem(item(L.t("menu.checkUpdates")) { Updates.shared.check(silent: false) })
        m.addItem(.separator())
        let services = NSMenu(title: L.t("menu.services"))
        m.addItem(sub(L.t("menu.services"), services))
        NSApp.servicesMenu = services
        m.addItem(.separator())
        m.addItem(system(L.t("menu.hide"), #selector(NSApplication.hide(_:)), "h"))
        m.addItem(system(L.t("menu.hideOthers"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        m.addItem(system(L.t("menu.showAll"), #selector(NSApplication.unhideAllApplications(_:))))
        m.addItem(.separator())
        m.addItem(system(L.t("menu.quit"), #selector(NSApplication.terminate(_:)), "q"))
        return m
    }

    private static func file() -> NSMenu {
        let model = AppModel.shared
        let m = NSMenu(title: L.t("menu.file"))
        let add = NSMenu(title: L.t("tree.add"))
        add.addItem(item(L.t("tree.addFolder"), "n", [.command, .shift]) { model.newItem(.folder) })
        add.addItem(.separator())
        add.addItem(item(L.t("tree.addRdp"), "n") { model.newItem(.rdp) })
        add.addItem(item(L.t("tree.addSsh"), "n", [.command, .option]) { model.newItem(.ssh) })
        add.addItem(item(L.t("tree.addFtp")) { model.newItem(.ftp) })
        m.addItem(sub(L.t("tree.add"), add))
        m.addItem(.separator())
        m.addItem(item(L.t("menu.importAny"), "i", [.command, .shift]) { ImportExport.shared.importFile() })
        m.addItem(item(L.t("menu.exportRdm")) { ImportExport.shared.export(format: .rdm, folderIds: nil) })
        m.addItem(item(L.t("menu.exportShare")) { ImportExport.shared.export(format: .share, folderIds: nil) })
        m.addItem(.separator())
        // ⌘W closes the tab in the main window, and any other window (Settings, About) itself.
        m.addItem(item(L.t("menu.closeTab"), "w") {
            if let k = NSApp.keyWindow, k !== MainWindow.shared.window { k.performClose(nil) } else { model.closeActiveTab() }
        })
        m.addItem(item(L.t("menu.closeWindow"), "w", [.command, .shift]) { NSApp.keyWindow?.performClose(nil) })
        m.addItem(item(L.t("menu.reopenTab"), "t", [.command, .shift], enabled: { !model.closedNodes.isEmpty }) { model.reopenClosedTab() })
        return m
    }

    /// Edit as in Orkestro: Undo/Redo, Cut/Copy/Paste/Select All, Find, Rename/Delete. The
    /// standard ones go to whatever has the keyboard, and are greyed out by it.
    private static func edit() -> NSMenu {
        let model = AppModel.shared
        let m = NSMenu(title: L.t("menu.edit"))
        m.addItem(system(L.t("menu.undo"), Selector(("undo:")), "z", target: .chain))
        m.addItem(system(L.t("menu.redo"), Selector(("redo:")), "z", [.command, .shift], target: .chain))
        m.addItem(.separator())
        m.addItem(system(L.t("menu.cut"), #selector(NSText.cut(_:)), "x", target: .chain))
        m.addItem(system(L.t("menu.copy"), #selector(NSText.copy(_:)), "c", target: .chain))
        m.addItem(system(L.t("menu.paste"), #selector(NSText.paste(_:)), "v", target: .chain))
        m.addItem(system(L.t("menu.selectAll"), #selector(NSText.selectAll(_:)), "a", target: .chain))
        m.addItem(.separator())
        m.addItem(item(L.t("menu.find"), "f") { model.find() })
        m.addItem(.separator())
        m.addItem(item(L.t("menu.rename"), enabled: { model.selectedId != nil }) {
            if let id = model.selectedId { model.renamingId = id }
        })
        m.addItem(item(L.t("menu.delete"), enabled: { model.selectedId != nil }) {
            if let id = model.selectedId { model.delete(id) }
        })
        return m
    }

    private static func view() -> NSMenu {
        let model = AppModel.shared
        let m = NSMenu(title: L.t("menu.view"))
        m.addItem(item(L.t("menu.toggleSidebar"), "s", [.command, .control]) { model.toggleSidebar() })
        m.addItem(item(L.t("menu.toggleHome"), "h", [.command, .control]) {
            model.updateSettings { $0.set("showHome", !$0.bool("showHome")) }
        })
        m.addItem(.separator())
        m.addItem(item(L.t("menu.fontBigger"), "=") { model.terminalFont(+1) })
        m.addItem(item(L.t("menu.fontSmaller"), "-") { model.terminalFont(-1) })
        m.addItem(item(L.t("menu.fontReset"), "0") { model.terminalFont(0) })
        m.addItem(.separator())
        // Ours, so macOS adds no full screen item of its own (the window titles it Enter / Exit).
        m.addItem(system(L.t("menu.fullScreen"), #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control], target: .chain))
        return m
    }

    private static func tools() -> NSMenu {
        let m = NSMenu(title: L.t("menu.tools"))
        m.addItem(item(L.t("menu.sendCad")) { Sessions.shared.sendCtrlAltDel() })
        return m
    }

    private static func window() -> NSMenu {
        let m = NSMenu(title: L.t("menu.window"))
        m.addItem(system(L.t("menu.minimize"), #selector(NSWindow.performMiniaturize(_:)), "m", target: .chain))
        m.addItem(system(L.t("menu.zoom"), #selector(NSWindow.performZoom(_:)), target: .chain))
        m.addItem(.separator())
        m.addItem(system(L.t("menu.front"), #selector(NSApplication.arrangeInFront(_:))))
        return m
    }

    /// Help: the app's help menu (NSApp.helpMenu), so macOS puts its search field on top.
    private static func help() -> NSMenu {
        let m = NSMenu(title: L.t("menu.help"))
        m.addItem(item(L.t("menu.github")) { NSWorkspace.shared.open(Updates.repoURL) })
        m.addItem(.separator())
        m.addItem(item(L.t("menu.showLog")) { Log.shared.reveal() })
        return m
    }

    // MARK: items

    /// Where a standard item's action goes: to the app, or along the responder chain.
    enum Target { case app, chain }

    private static func sub(_ title: String, _ menu: NSMenu) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        menu.title = title
        i.submenu = menu
        return i
    }

    /// An item of ours: runs `run`; greyed out while `enabled` says no.
    private static func item(_ title: String, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command,
                             enabled: (() -> Bool)? = nil, _ run: @escaping () -> Void) -> NSMenuItem {
        let action = MenuAction(run: run, enabled: enabled)
        let i = NSMenuItem(title: title, action: #selector(MenuAction.fire), keyEquivalent: key)
        i.keyEquivalentModifierMask = mods
        i.target = action
        i.representedObject = action
        return i
    }

    /// A standard item: its action goes to NSApp (target NSApp) or along the responder chain
    /// (target nil), which also decides whether it is enabled.
    private static func system(_ title: String, _ action: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command,
                               target: Target = .app) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = mods
        i.target = target == .app ? NSApp : nil
        return i
    }
}

/// The target of one of our menu items (kept alive by the item's representedObject).
@MainActor
final class MenuAction: NSObject, NSMenuItemValidation {
    let run: () -> Void
    let enabled: (() -> Bool)?

    init(run: @escaping () -> Void, enabled: (() -> Bool)?) {
        self.run = run
        self.enabled = enabled
    }

    @objc func fire() { run() }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { enabled?() ?? true }
}
#endif
