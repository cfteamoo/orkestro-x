#if os(macOS)
import AppKit
import OrkestroCore
import SwiftUI
import UniformTypeIdentifiers

/// A picked file on its way into the tree: locked (.orkestro-share waiting for its password)
/// or read (its folders to choose from).
struct ImportFlow: Identifiable {
    let id = UUID()
    var fileName: String
    /// .orkestro-share text until it is unlocked.
    var locked: String?
    var file: ImportFile?
    var target: String?
}

/// Export: what to write (whole tree / checked folders); for .orkestro-share, a password; for
/// .rdm, with or without the connections' passwords.
struct ExportFlow: Identifiable {
    enum Format { case rdm, share }
    let id = UUID()
    var format: Format
    /// Preset folders (from the tree's menu); nil = let the user choose.
    var folderIds: [String]?
    var name: String
}

@MainActor
final class ImportExport {
    static let shared = ImportExport()
    typealias Format = ExportFlow.Format

    private var model: AppModel { AppModel.shared }

    // MARK: import

    func importFile(target: String? = nil) {
        let panel = NSOpenPanel()
        panel.title = L.t("rdm.importTitle")
        panel.allowedContentTypes = ["rdm", "xml", Share.fileExtension].compactMap { UTType(filenameExtension: $0) } + [.xml]
        panel.allowsOtherFileTypes = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let name = url.lastPathComponent
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            if Share.isShareFile(text) {
                model.importFlow = ImportFlow(fileName: name, locked: text, target: target)
                return
            }
            if Rdm.isProtected(text) {
                notice(L.t("rdm.importFailed"), [L.t("rdm.protectedFile")], style: .critical)
                return
            }
            model.importFlow = ImportFlow(fileName: name, file: try Rdm.parse(text), target: target)
        } catch {
            notice(L.t("rdm.importFailed"), [error.localizedDescription], style: .critical)
        }
    }

    /// Decrypt a picked .orkestro-share file; returns the error text for the sheet.
    func unlock(_ flow: ImportFlow, password: String) async -> String? {
        guard let text = flow.locked else { return nil }
        do {
            let file = try await Task.detached { try Share.decode(text, password: password) }.value
            var f = flow
            f.locked = nil
            f.file = file
            model.importFlow = f
            return nil
        } catch Share.ShareError.wrongPassword {
            return L.t("rdm.wrongPassword")
        } catch {
            return L.t("rdm.importFailed")
        }
    }

    /// checked: folder keys (Rdm.key) to import, or nil for everything.
    func run(_ flow: ImportFlow, target: String?, checked: Set<String>?) {
        model.importFlow = nil
        guard let all = flow.file else { return }
        let file = checked.map { all.selecting($0) } ?? all
        // New folders and connections take the file's VPN only when this Mac has it (asked fresh;
        // no answer from macOS means none is known, so none is set).
        Task {
            let vpns = await VpnController.shared.serviceNames() ?? []
            self.finish(file, all: all, target: target, localVpns: vpns)
        }
    }

    private func finish(_ file: ImportFile, all: ImportFile, target: String?, localVpns: [String]) {
        do {
            let r = try Rdm.build(file, into: model.nodes, target: target, localVpns: localVpns) { try model.store.encrypt($0) }
            model.nodes = r.nodes
            if let t = target, let opened = Tree.expand(model.nodes, to: t) { model.nodes = opened }
            model.save()
            var lines = [L.t("rdm.counts", r.folders, r.rdp, r.ssh, r.ftp > 0 ? L.t("rdm.ftpPart", r.ftp) : "")]
            if r.updated > 0 { lines.append(L.t("rdm.updated", r.updated)) }
            lines.append(L.t("rdm.passwordsImported", r.passwordsImported))
            if r.passwordsFailed > 0 { lines.append(L.t("rdm.passwordsFailed", r.passwordsFailed)) }
            if !r.missingVpns.isEmpty { lines.append(L.t("rdm.missingVpnsDone", r.missingVpns.joined(separator: ", "))) }
            for s in all.skipped { lines.append(L.t("rdm.skipped", s.name, s.type)) }
            let warn = r.passwordsFailed > 0 || !all.skipped.isEmpty || !r.missingVpns.isEmpty
            notice(L.t("rdm.importDone"), lines, style: warn ? .warning : .informational)
        } catch {
            notice(L.t("rdm.importFailed"), [model.message(error)], style: .critical)
        }
    }

    // MARK: export

    func export(format: Format, folderIds: [String]?) {
        // With a master password, an export of passwords asks for it again: the app may have
        // been left open.
        guard confirmMasterPassword() else { return }
        guard let ids = folderIds, let first = ids.first, let folder = model.node(first) else {
            model.exportFlow = ExportFlow(format: format, folderIds: nil, name: "Orkestro")
            return
        }
        // A folder from the tree: with every folder inside it. Both formats go through the sheet:
        // .orkestro-share asks for a password, .rdm whether the passwords go into the file.
        let inside = Tree.descendantIds(model.nodes, of: folder.id).filter { model.node($0)?.isFolder == true }
        let all = [folder.id] + Array(inside)
        model.exportFlow = ExportFlow(format: format, folderIds: all, name: folder.name)
    }

    /// Save panel, then the file. folderIds nil = the whole tree. `rdmPasswords`: an .rdm with the
    /// connections' passwords (in RDM's own, readable form) or without them.
    func write(format: Format, folderIds: [String]?, password: String?, name: String, rdmPasswords: Bool = true) {
        model.exportFlow = nil
        let panel = NSSavePanel()
        let ext = format == .rdm ? "rdm" : Share.fileExtension
        panel.title = L.t(format == .rdm ? "rdm.exportTitle" : "rdm.exportShareTitle")
        panel.nameFieldStringValue = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_") + "." + ext
        if let t = UTType(filenameExtension: ext) { panel.allowedContentTypes = [t] }
        panel.allowsOtherFileTypes = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let nodes = model.nodes
        let store = model.store
        let sel = folderIds.map(Set.init)
        do {
            let text: String
            let count: Int
            if format == .rdm {
                let r = try Rdm.export(nodes, folders: sel, passwords: rdmPasswords, decrypt: { try store.decrypt($0) })
                text = r.xml
                count = r.passwords
            } else {
                let entries = try Share.entries(nodes, folderIds: sel, decrypt: { try store.decrypt($0) })
                text = try Share.encode(entries, password: password ?? "")
                count = entries.filter { $0["password"] != nil }.count
            }
            try Data(text.utf8).write(to: url, options: .atomic)
            let saved = format == .share ? L.t("rdm.savedShare", count)
                : rdmPasswords ? L.t("rdm.saved", count) : L.t("rdm.savedNoPasswords")
            var lines = [saved]
            // An .rdm has no FTP/SFTP connections: say how many were left out.
            let skipped = format == .rdm ? Rdm.exportSkipped(nodes, folders: sel) : 0
            if skipped > 0 { lines.append(L.t("rdm.ftpSkipped", skipped)) }
            notice(L.t("rdm.exportDone"), lines, style: skipped > 0 ? .warning : .informational)
        } catch {
            notice(L.t("rdm.exportFailed"), [model.message(error)], style: .critical)
        }
    }

    /// The password is asked for again when the user has set their own and this Mac does not
    /// remember it (the strict setting); true otherwise, or when it was typed right.
    private func confirmMasterPassword() -> Bool {
        guard model.store.hasOwnPassword, !model.settings.rememberMaster else { return true }
        let a = NSAlert()
        a.messageText = L.t("rdm.masterTitle")
        a.informativeText = L.t("rdm.masterText")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        a.accessoryView = field
        a.addButton(withTitle: L.t("common.ok"))
        a.addButton(withTitle: L.t("common.cancel"))
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return false }
        if model.store.isMasterPassword(field.stringValue) { return true }
        notice(L.t("rdm.exportFailed"), [L.t("vault.wrongMaster")], style: .warning)
        return false
    }

    private func notice(_ title: String, _ lines: [String], style: NSAlert.Style) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = lines.joined(separator: "\n")
        a.alertStyle = style
        if let w = NSApp.keyWindow { a.beginSheetModal(for: w) } else { Task { _ = await a.confirmed() } }
    }
}

// MARK: - sheets

/// Folders with checkboxes: checking a folder checks everything inside; any nested folder can
/// then be unchecked on its own.
struct FolderChecklist: View {
    struct Item: Identifiable, Hashable {
        var id: String
        var name: String
        var parent: String?
    }

    let items: [Item]
    @Binding var checked: Set<String>

    private var rows: [(item: Item, depth: Int)] {
        var out: [(Item, Int)] = []
        func walk(_ p: String?, _ d: Int) {
            for i in items.filter({ $0.parent == p }).sorted(by: { Tree.compareNames($0.name, $1.name) }) {
                out.append((i, d))
                walk(i.id, d + 1)
            }
        }
        walk(nil, 0)
        return out.map { (item: $0.0, depth: $0.1) }
    }

    private func descendants(_ id: String) -> [String] {
        var out: [String] = []
        func walk(_ p: String) {
            for i in items where i.parent == p {
                out.append(i.id)
                walk(i.id)
            }
        }
        walk(id)
        return out
    }

    var body: some View {
        if items.isEmpty {
            Text(L.t("rdm.noFolders")).foregroundStyle(.secondary).padding(8)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Spacer()
                    Button(L.t("rdm.selectAll")) { checked = Set(items.map(\.id)) }
                    Button(L.t("rdm.clearAll")) { checked = [] }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(rows, id: \.item.id) { row in
                            Toggle(isOn: Binding(
                                get: { checked.contains(row.item.id) },
                                set: { on in
                                    for x in [row.item.id] + descendants(row.item.id) {
                                        if on { checked.insert(x) } else { checked.remove(x) }
                                    }
                                }
                            )) {
                                Label(row.item.name, systemImage: "folder")
                            }
                            .toggleStyle(.checkbox)
                            .padding(.leading, CGFloat(row.depth) * 18)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
            }
        }
    }
}

/// Destination choices: the top level, then every folder of the tree, indented.
private func destinations(_ nodes: [Node]) -> [(id: String?, label: String)] {
    var out: [(id: String?, label: String)] = [(nil, L.t("rdm.root"))]
    func walk(_ p: String?, _ depth: Int) {
        for n in Tree.children(nodes, of: p, manual: false) where n.isFolder {
            out.append((n.id, String(repeating: "    ", count: depth + 1) + n.name))
            walk(n.id, depth + 1)
        }
    }
    walk(nil, 0)
    return out
}

struct ImportSheet: View {
    @Environment(AppModel.self) private var model
    let flow: ImportFlow
    @State private var target: String?
    @State private var all = true
    @State private var checked = Set<String>()
    @State private var password = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if flow.locked != nil { unlockStep } else if let file = flow.file { chooseStep(file) }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            target = flow.target
            VpnController.shared.loadServices()
        }
    }

    private var unlockStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L.t("rdm.unlockTitle")).font(.headline)
            Text(flow.fileName).foregroundStyle(.secondary)
            Text(L.t("rdm.unlockNote")).font(.callout)
            SecureField(L.t("rdm.sharePassword"), text: $password)
                .textFieldStyle(.roundedBorder)
                .onSubmit(unlock)
            if let e = error { Text(e).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(L.t("common.cancel")) { model.importFlow = nil }.keyboardShortcut(.cancelAction)
                Button(L.t("rdm.unlock"), action: unlock)
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty || busy)
            }
        }
    }

    private func unlock() {
        guard !password.isEmpty, !busy else { return }
        busy = true
        Task {
            error = await ImportExport.shared.unlock(flow, password: password)
            busy = false
        }
    }

    /// Folders of the file as checklist items (ids are their path keys).
    private func items(_ file: ImportFile) -> [FolderChecklist.Item] {
        file.folders.map { p in
            FolderChecklist.Item(id: Rdm.key(p), name: p.last ?? "", parent: p.count > 1 ? Rdm.key(Array(p.dropLast())) : nil)
        }
    }

    /// "DC01 (10.0.0.5), web (web.example.test) and 3 more".
    private func updateNames(_ nodes: [Node]) -> String {
        let shown = nodes.prefix(8).map { $0.host.isEmpty ? $0.name : "\($0.name) (\($0.host))" }.joined(separator: ", ")
        return nodes.count > 8 ? shown + " " + L.t("rdm.andMore", nodes.count - 8) : shown
    }

    private func chooseStep(_ file: ImportFile) -> some View {
        let c = file.counts
        return VStack(alignment: .leading, spacing: 12) {
            Text(L.t("rdm.importTitle")).font(.headline)
            Text(L.t("rdm.fileInfo", flow.fileName, c.rdp, c.ssh, c.ftp > 0 ? L.t("rdm.ftpInfo", c.ftp) : ""))
                .foregroundStyle(.secondary)
            Picker(L.t("rdm.where"), selection: $target) {
                ForEach(destinations(model.nodes), id: \.id) { d in Text(d.label).tag(d.id) }
            }
            GroupBox(L.t("rdm.what")) {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("", selection: $all) {
                        Text(L.t("rdm.whatAll")).tag(true)
                        Text(L.t("rdm.whatSelected")).tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    if !all { FolderChecklist(items: items(file), checked: $checked) }
                }
                .padding(6)
            }
            // Connections already in the tree that the file would change (same name and address
            // in the same folder): shown before anything is imported.
            let chosen = all ? file : file.selecting(checked)
            let updates = Rdm.updates(chosen, in: model.nodes, target: target)
            if !updates.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L.t("rdm.willUpdate", updates.count)).font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(updateNames(updates)).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // VPNs the file names for new folders and connections that this Mac doesn't have
            // (shown once macOS has given its list; the sheet asks for it when it opens).
            let vpnList = VpnController.shared
            if vpnList.servicesLoaded {
                let missing = Rdm.missingVpns(chosen, in: model.nodes, target: target,
                                              localVpns: vpnList.services.map(\.name))
                if !missing.isEmpty {
                    Text(L.t("rdm.missingVpns", missing.joined(separator: ", "))).font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button(L.t("common.cancel")) { model.importFlow = nil }.keyboardShortcut(.cancelAction)
                Button(L.t("rdm.importButton")) {
                    ImportExport.shared.run(flow, target: target, checked: all ? nil : checked)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!all && checked.isEmpty)
            }
        }
    }
}

struct ExportSheet: View {
    @Environment(AppModel.self) private var model
    let flow: ExportFlow
    @State private var all = true
    @State private var checked = Set<String>()
    @State private var password = ""
    @State private var again = ""
    /// .rdm: write the connections' passwords into the file.
    @State private var rdmPasswords = true

    private var share: Bool { flow.format == .share }

    private var passwordError: String? {
        guard share else { return nil }
        if password.count < 6 { return L.t("rdm.shareTooShort") }
        if password != again { return L.t("rdm.shareMismatch") }
        return nil
    }

    private var folderItems: [FolderChecklist.Item] {
        model.nodes.filter(\.isFolder).map { FolderChecklist.Item(id: $0.id, name: $0.name, parent: $0.parentId) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L.t(share ? "rdm.exportShareTitle" : "rdm.exportTitle")).font(.headline)
            if flow.folderIds == nil {
                GroupBox(L.t("rdm.exportWhat")) {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("", selection: $all) {
                            Text(L.t("rdm.exportAll")).tag(true)
                            Text(L.t("rdm.exportSelected")).tag(false)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        if !all { FolderChecklist(items: folderItems, checked: $checked) }
                    }
                    .padding(6)
                }
            } else {
                Text(flow.name).foregroundStyle(.secondary)
            }
            if share {
                GroupBox {
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                        GridRow {
                            Text(L.t("rdm.sharePassword")).gridColumnAlignment(.trailing)
                            SecureField("", text: $password).textFieldStyle(.roundedBorder)
                        }
                        GridRow {
                            Text(L.t("rdm.sharePasswordAgain"))
                            SecureField("", text: $again).textFieldStyle(.roundedBorder)
                        }
                    }
                    .padding(6)
                    if !password.isEmpty, let e = passwordError {
                        Text(e).font(.caption).foregroundStyle(.red)
                    }
                    Text(L.t("rdm.shareHint")).font(.caption).foregroundStyle(.secondary)
                }
            } else {
                // An .rdm keeps passwords in a form anyone with the file can read: say so, and
                // offer the file without them.
                GroupBox(L.t("rdm.exportPasswords")) {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("", selection: $rdmPasswords) {
                            Text(L.t("rdm.withPasswords")).tag(true)
                            Text(L.t("rdm.withoutPasswords")).tag(false)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        Text(L.t("rdm.exportWarn")).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(6)
                }
            }
            HStack {
                Spacer()
                Button(L.t("common.cancel")) { model.exportFlow = nil }.keyboardShortcut(.cancelAction)
                Button(L.t("rdm.exportButton")) {
                    let ids = flow.folderIds ?? (all ? nil : Array(checked))
                    ImportExport.shared.write(format: flow.format, folderIds: ids, password: share ? password : nil, name: flow.name,
                                              rdmPasswords: rdmPasswords)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(passwordError != nil || (flow.folderIds == nil && !all && checked.isEmpty))
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
#endif
