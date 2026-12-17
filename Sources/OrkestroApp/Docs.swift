#if os(macOS)
import AppKit
import OrkestroCore
import SwiftUI

/// "Open Documentation" in a connection's menu (Settings → General → Documentation): the notes
/// file of the server is looked for in the chosen folders (`DocSearch`: by the saved password,
/// then by the address) and opened in the program macOS has for it; several fit — the user
/// chooses in `DocsSheet`. The folders are searched anew every time, off the main thread; the
/// password stays in memory, is not logged and is in no message.
@MainActor
enum Docs {
    static func open(_ node: Node, model: AppModel) {
        guard !node.isFolder else { return }
        let paths = model.settings.docsFolders
        guard !paths.isEmpty else { model.toast(L.t("docs.noFolders"), tone: .error); return }
        let folders = paths.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let password = node.password.flatMap { try? model.store.decrypt($0) }
        let address = node.host
        let types = model.settings.docsTypes
        Task { @MainActor in
            // A search longer than a quarter of a second says so (the owner's figure).
            let slow = Task { @MainActor () -> UUID? in
                try? await Task.sleep(for: .milliseconds(250))
                return Task.isCancelled ? nil : model.toast(L.t("docs.searching"), sticky: true, bar: .busy)
            }
            let report = await Task.detached(priority: .userInitiated) {
                DocSearch.search(password: password, address: address, folders: folders, types: types)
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
            let walk = String(format: "%.2f", report.walkSeconds)
            Log.shared.info("docs: \(result); \(report.files) text file(s) of \(types.isEmpty ? "any type" : types.joined(separator: ", ")), \(megabytes) MB read in \(seconds) s (the walk through \(report.seen) file(s) \(walk) s), \(report.notDownloaded) not downloaded skipped")
            guard let found = report.found else { model.toast(L.t("docs.notFound")); return }
            if found.files.count == 1 {
                show(found.files[0])
            } else {
                // Several fit: the user chooses in a sheet (DocsSheet).
                model.docsChoice = DocsChoice(
                    server: node.host.isEmpty ? node.name : "\(node.name) · \(node.host)",
                    items: found.matches.map { m in
                        DocsChoice.Item(
                            url: m.url, place: place(m.url, folders: folders), date: DocSearch.modified(m.url),
                            why: L.t(m.password ? (m.address ? "docs.why.both" : "docs.why.password") : "docs.why.address"))
                    })
            }
        }
    }

    /// In the program macOS opens such a file with; a text file macOS has no program for (no
    /// extension, .conf) opens in TextEdit.
    static func show(_ url: URL) {
        if NSWorkspace.shared.open(url) { return }
        guard let textEdit = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") else {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return
        }
        NSWorkspace.shared.open([url], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    /// "Folder/sub": the chosen folder's name and the file's folder inside it.
    private static func place(_ file: URL, folders: [URL]) -> String {
        let dir = file.deletingLastPathComponent().standardizedFileURL.path
        for folder in folders {
            let root = folder.standardizedFileURL.path
            if dir == root || dir.hasPrefix(root + "/") { return folder.lastPathComponent + String(dir.dropFirst(root.count)) }
        }
        return (dir as NSString).abbreviatingWithTildeInPath
    }
}

/// Several files fit a server: what the sheet shows.
struct DocsChoice: Identifiable {
    struct Item: Identifiable {
        let url: URL
        /// The folder the file lies in, from the chosen folder down.
        let place: String
        let date: Date
        /// What of the server the file holds: "password and address", "address", "password only".
        let why: String
        var id: URL { url }
    }
    let id = UUID()
    /// "Name · address" of the connection.
    let server: String
    /// The file changed last first.
    let items: [Item]
}

/// The files that fit, all in sight (it was a pop-up button showing one): the name and, at the
/// row's end, what of the server the file holds; under them the folder and the day it was changed. A double click or Return opens the chosen one and closes
/// the sheet; Escape closes it. A long folder path loses its start, not its end.
struct DocsSheet: View {
    @Environment(AppModel.self) private var model
    let choice: DocsChoice
    @State private var selected: URL?
    @FocusState private var listFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L.t("docs.chooseTitle")).font(.headline)
                Text(choice.server).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            List(choice.items, selection: $selected) { item in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 12)
                        Text(item.why).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    }
                    Text(verbatim: "\(item.place) · \(item.date.formatted(date: .numeric, time: .omitted))")
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
                .padding(.vertical, 2)
            }
            .contextMenu(forSelectionType: URL.self, menu: { _ in EmptyView() }, primaryAction: { urls in
                if let url = urls.first { open(url) }
            })
            .listStyle(.bordered)
            .focused($listFocused)
            .frame(height: CGFloat(min(choice.items.count, 7)) * 44 + 10)
            HStack {
                Spacer()
                Button(L.t("common.cancel")) { model.docsChoice = nil }
                    .keyboardShortcut(.cancelAction)
                Button(L.t("docs.open")) { if let selected { open(selected) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected == nil)
            }
        }
        .padding(16)
        .frame(width: 480)
        .onAppear {
            selected = choice.items.first?.url
            listFocused = true
        }
    }

    private func open(_ url: URL) {
        model.docsChoice = nil
        Docs.show(url)
    }
}
#endif
