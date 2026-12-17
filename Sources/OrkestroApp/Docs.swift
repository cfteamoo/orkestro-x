#if os(macOS)
import AppKit
import OrkestroCore

/// "Open Documentation" in a connection's menu (Settings → General → Documentation): the notes
/// file of the server is looked for in the chosen folders (`DocSearch`: by the saved password,
/// then by the address) and opened in the program macOS has for it. The folders are searched
/// anew every time, off the main thread; the password stays in memory, is not logged and is in
/// no message.
@MainActor
enum Docs {
    static func open(_ node: Node, model: AppModel) {
        guard !node.isFolder else { return }
        let paths = model.settings.docsFolders
        guard !paths.isEmpty else { model.toast(L.t("docs.noFolders"), tone: .error); return }
        let folders = paths.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let password = node.password.flatMap { try? model.store.decrypt($0) }
        let address = node.host
        Task { @MainActor in
            let found = await Task.detached(priority: .userInitiated) {
                DocSearch.find(password: password, address: address, folders: folders)
            }.value
            guard let found else {
                Log.shared.info("docs: nothing found in \(folders.count) folder(s)")
                model.toast(L.t("docs.notFound"))
                return
            }
            Log.shared.info("docs: \(found.files.count) file(s) by the \(found.by == .password ? "password" : "address")")
            if found.files.count == 1 {
                show(found.files[0])
            } else if let url = choose(found.files, folders: folders) {
                show(url)
            }
        }
    }

    /// In the program macOS opens such a file with; a text file macOS has no program for (no
    /// extension, .conf) opens in TextEdit.
    private static func show(_ url: URL) {
        if NSWorkspace.shared.open(url) { return }
        guard let textEdit = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") else {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return
        }
        NSWorkspace.shared.open([url], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    /// Several files fit: the user chooses. Each is named by its path inside its folder.
    private static func choose(_ files: [URL], folders: [URL]) -> URL? {
        let a = NSAlert()
        a.messageText = L.t("docs.chooseTitle")
        a.informativeText = L.t("docs.chooseText")
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 360, height: 26), pullsDown: false)
        // Items of a menu, not titles: two files of one name in different folders both stay.
        for f in files { popup.menu?.addItem(NSMenuItem(title: name(f, folders: folders), action: nil, keyEquivalent: "")) }
        popup.selectItem(at: 0)
        a.accessoryView = popup
        a.addButton(withTitle: L.t("docs.open"))
        a.addButton(withTitle: L.t("common.cancel"))
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let i = popup.indexOfSelectedItem
        return files.indices.contains(i) ? files[i] : nil
    }

    /// "Folder/sub/file.txt": the chosen folder's name and the path inside it.
    private static func name(_ file: URL, folders: [URL]) -> String {
        let path = file.standardizedFileURL.path
        for folder in folders {
            let root = folder.standardizedFileURL.path
            if path.hasPrefix(root + "/") { return folder.lastPathComponent + String(path.dropFirst(root.count)) }
        }
        return (path as NSString).abbreviatingWithTildeInPath
    }
}
#endif
