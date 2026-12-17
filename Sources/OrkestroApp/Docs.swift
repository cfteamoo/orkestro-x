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
            // A search that takes a moment says so.
            let slow = Task { @MainActor () -> UUID? in
                try? await Task.sleep(for: .milliseconds(500))
                return Task.isCancelled ? nil : model.toast(L.t("docs.searching"), sticky: true, bar: .busy)
            }
            let report = await Task.detached(priority: .userInitiated) {
                DocSearch.search(password: password, address: address, folders: folders)
            }.value
            slow.cancel()
            if let notice = await slow.value { model.dismiss(toast: notice) }
            // Numbers only: no password, no file names.
            let result: String
            if let f = report.found {
                result = "\(f.files.count) file(s) by the \(f.by == .password ? "password" : "address")"
            } else {
                result = "nothing found"
            }
            let megabytes = String(format: "%.1f", Double(report.bytes) / 1_048_576)
            let seconds = String(format: "%.2f", report.seconds)
            Log.shared.info("docs: \(result); \(report.files) text file(s), \(megabytes) MB read in \(seconds) s, \(report.notDownloaded) not downloaded skipped")
            guard let found = report.found else { model.toast(L.t("docs.notFound")); return }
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
