#if os(macOS)
import AppKit
import Observation
import OrkestroCore
import SwiftUI

/// A tab in the tab bar: Home or a session.
struct TabItem: Identifiable, Equatable {
    enum Kind: Equatable { case home, ssh, rdp, files }
    let id: String
    var kind: Kind
    var nodeId: String?
    var title: String
}

enum Phase: Equatable {
    case loading
    case locked
    case offerCopy
    case error(String)
    case ready
}

/// Everything the window shows. One instance for the app, used on the main thread.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let store = VaultStore(paths: .standard())
    let version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0"

    var phase: Phase = .loading
    var nodes: [Node] = []
    var settings = OrkestroCore.Settings()

    var selectedId: String?
    var renamingId: String?
    /// The tree has the keyboard (selection blue) or not (selection grey), and a request to give it.
    var treeFocused = false
    var treeFocusRequest = 0
    /// Where a dragged tree row would land, for the line (or the folder outline).
    var treeDrop: TreeDrop?
    var query = ""

    var tabs: [TabItem] = [TabItem(id: "home", kind: .home, nodeId: nil, title: "")]
    var activeTabId = "home"
    /// Bumped to ask the active session view to take the keyboard.
    var focusRequest = 0

    /// Connection / folder being edited (a copy; saved on OK). New ones aren't in `nodes` yet.
    var editing: Node?
    var editingIsNew = false
    var editingPassword = ""
    var editingPasswordChanged = false

    var sidebarVisible = true
    var fullScreen = false
    /// Bumped after the window changed size: the toolbar is laid out again.
    var layoutTick = 0
    /// Whether the user wants the sidebar (`sidebarVisible` is what the split view shows now:
    /// macOS may collapse it by itself, and then it is opened again).
    var sidebarWanted = true
    /// Where the tabs are, for their backgrounds drawn under the window toolbar.
    var strip = TabStripGeometry()
    /// The window toolbar's height (the window's frame minus its content layout rect).
    var toolbarHeight: CGFloat = 38
    /// The UI language, observed by the menu bar (L.lang itself is not observable).
    var uiLanguage: Lang = L.lang
    /// The sidebar's edge or the window is moving: the tab strip keeps a margin, and the first
    /// tab's fill keeps its settled length (measured mid-move, it overshot or fell short).
    var stripMoving = false

    /// The tabs' toolbar item measured (ToolbarRowProbe).
    func stripMeasured(top: CGFloat, bottom: CGFloat, stripMinX: CGFloat, columnMinX: CGFloat?) {
        var g = strip
        let t = min(20, max(0, top)), b = min(20, max(0, bottom))
        if abs(t - g.extTop) > 0.25 { g.extTop = t }
        if abs(b - g.extBottom) > 0.25 { g.extBottom = b }
        if abs(stripMinX - g.stripMinX) > 0.5 { g.stripMinX = stripMinX }
        if let c = columnMinX, abs(c - g.detailMinX) > 0.5 { g.detailMinX = c }
        if !stripMoving { g.settleLeft() }
        if g != strip { strip = g }
    }

    func settleStrip() {
        var g = strip
        g.settleLeft()
        if g != strip { strip = g }
    }

    /// Where WindowStrip is and where the sidebar ends (StripView measures both at once).
    var bar = BarGeometry()

    /// The sidebar's width now.
    var sidebarWidthNow: CGFloat = 280
    /// Measured on this Mac, in window coordinates: the sidebar's right edge and where the row of
    /// toolbar icons over it starts (nil until measured).
    var sidebarMaxX: CGFloat?
    var iconRowX: CGFloat?
    /// The width of all toolbar icons side by side (room for them when the sidebar is hidden).
    var iconRowNaturalWidth: CGFloat = 0

    func toggleSidebar() {
        sidebarWanted.toggle()
        sidebarVisible = sidebarWanted
    }
    /// Bumped by Edit → Find to focus the search field.
    var focusSearch = 0
    var aboutVisible = false
    var toasts: [Toast] = []
    var credentialAsk: CredentialAsk?
    var trustAsk: TrustAsk?
    var importFlow: ImportFlow?
    var exportFlow: ExportFlow?
    var backupError: String?

    private var clipboardClear: Task<Void, Never>?
    /// SwiftUI's own way to open the Settings window (set by the main view).
    @ObservationIgnored var openSettingsAction: (() -> Void)?

    private init() {}

    // MARK: Start

    func start() {
        do {
            if !store.exists && VaultStore.orkestroVaultExists(.orkestro()) {
                phase = .offerCopy
                return
            }
            try openVault()
        } catch {
            phase = .error(message(error))
        }
    }

    func openVault() throws {
        let status = try store.open()
        settings = store.settings
        applyLanguage()
        if status == .locked {
            phase = .locked
        } else {
            didUnlock()
        }
    }

    func unlock(_ password: String) -> String? {
        do {
            try store.unlock(password: password)
            didUnlock()
            return nil
        } catch {
            return message(error)
        }
    }

    private func didUnlock() {
        nodes = store.nodes
        settings = store.settings
        applyLanguage()
        phase = .ready
        _ = try? store.backupIfNewVersion(version)
        runAutoBackup()
        VpnController.shared.refresh()
        if settings.bool("checkUpdates") { Updates.shared.check(silent: true) }
    }

    func copyFromOrkestro() {
        do {
            try store.copyFromOrkestro(.orkestro())
            if store.status == .locked {
                settings = store.settings
                applyLanguage()
                phase = .locked
            } else {
                didUnlock()
            }
        } catch {
            phase = .error(message(error))
        }
    }

    func startEmpty() {
        do { try openVault() } catch { phase = .error(message(error)) }
    }

    func runAutoBackup() {
        guard settings.bool("backupEnabled") else { return }
        do {
            try store.autoBackupIfDue(frequency: settings.string("backupFrequency"), keep: settings.int("backupKeep"))
            backupError = nil
        } catch {
            backupError = message(error)
        }
    }

    func applyLanguage() {
        L.lang = settings.language
        if uiLanguage != settings.language { uiLanguage = settings.language }
        tabs[0].title = L.t("tabs.home")
        UserDefaults.standard.set([settings.language.rawValue], forKey: "AppleLanguages")
        AppDelegate.hideSystemHelp()
    }

    func message(_ error: Error) -> String {
        if let e = error as? VaultError { return e.message }
        if let e = error as? VaultFormatError { return e.message }
        return error.localizedDescription
    }

    // MARK: Saving

    func save() {
        do {
            try store.save(nodes: nodes, settings: settings)
        } catch {
            toast(message(error), tone: .error)
        }
    }

    func updateSettings(_ change: (inout OrkestroCore.Settings) -> Void) {
        var s = settings
        change(&s)
        let langChanged = s.language != settings.language
        settings = s
        if langChanged { applyLanguage() }
        save()
    }

    // MARK: Tree

    func node(_ id: String?) -> Node? {
        guard let id else { return nil }
        return nodes.first { $0.id == id }
    }

    var selected: Node? { node(selectedId) }

    /// Folder that gets new items: the selected folder, or the selected connection's folder.
    var insertParent: String? {
        guard let s = selected else { return nil }
        return s.isFolder ? s.id : s.parentId
    }

    func toggleCollapsed(_ id: String) {
        guard let i = nodes.firstIndex(where: { $0.id == id }), nodes[i].isFolder else { return }
        nodes[i].collapsed.toggle()
        save()
    }

    func collapseAll() {
        for i in nodes.indices where nodes[i].isFolder { nodes[i].collapsed = true }
        save()
    }

    func reveal(_ id: String) {
        if let opened = Tree.expand(nodes, to: id) {
            nodes = opened
            save()
        }
        selectedId = id
    }

    /// Drop a row before / after / into another row, as in Orkestro: A–Z order only changes the folder.
    func drop(_ id: String, on targetId: String, at pos: TreeDrop.Position) {
        guard id != targetId, let target = node(targetId) else { return }
        if pos == .into { return move(id, to: target.id, before: nil) }
        let parent = target.parentId
        if !settings.sortManual { return move(id, to: parent, before: nil) }
        let siblings = Tree.children(nodes, of: parent, manual: true).filter { $0.id != id }
        guard let i = siblings.firstIndex(where: { $0.id == target.id }) else { return }
        let before = pos == .before ? target.id : (i + 1 < siblings.count ? siblings[i + 1].id : nil)
        if before == nil {
            // After the last one: the end of that folder (manual order kept).
            nodes = Tree.move(nodes, id: id, to: parent, before: nil)
            save()
        } else {
            move(id, to: parent, before: before)
        }
    }

    /// A connection with a tab: switch to that tab (a click on an open connection, as in Orkestro).
    func focusTab(of nodeId: String) {
        if let t = tabs.first(where: { $0.nodeId == nodeId }) { select(tab: t.id) }
    }

    func move(_ id: String, to parent: String?, before: String?) {
        let moved = Tree.move(nodes, id: id, to: parent, before: before)
        guard moved != nodes else { return }
        nodes = moved
        if !settings.sortManual, before != nil { settings.set("sort", "manual") }
        save()
    }

    func rename(_ id: String, to name: String) {
        renamingId = nil
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let i = nodes.firstIndex(where: { $0.id == id }) else { return }
        nodes[i].name = trimmed
        save()
    }

    func delete(_ id: String) {
        guard let n = node(id) else { return }
        let count = Tree.descendantIds(nodes, of: id).count
        let alert = NSAlert()
        alert.messageText = n.isFolder ? L.t("tree.confirmDeleteFolder", n.name) : L.t("tree.confirmDeleteConnection", n.name)
        alert.informativeText = n.isFolder && count > 0
            ? L.t("tree.deleteInside", count).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        alert.alertStyle = .warning
        alert.addButton(withTitle: L.t("tree.delete"))
        alert.addButton(withTitle: L.t("common.cancel"))
        alert.buttons[0].hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        nodes = Tree.remove(nodes, id: id)
        if selectedId == id { selectedId = nil }
        save()
    }

    func duplicate(_ id: String) {
        guard var n = node(id), !n.isFolder else { return }
        n.id = Node.newId()
        n.name = "\(n.name) \(L.t("tree.copySuffix"))"
        n.order = Tree.nextOrder(nodes, parentId: n.parentId)
        nodes.append(n)
        selectedId = n.id
        save()
    }

    // MARK: Editing

    /// parent: .some(id or nil) = that folder / the top level; nil = next to the selection.
    func newItem(_ kind: NodeKind, parent explicit: String?? = nil) {
        let parent: String? = explicit ?? insertParent
        var n = Node(kind: kind, name: "", parentId: parent, order: Tree.nextOrder(nodes, parentId: parent))
        if kind == .ftp {
            let p = FtpEncryption(rawValue: settings.string("ftpDefaultProtocol")) ?? .explicit
            n.encryption = p
            n.port = p.defaultPort
        }
        editing = n
        editingIsNew = true
        editingPassword = ""
        editingPasswordChanged = false
    }

    func edit(_ id: String) {
        guard let n = node(id) else { return }
        editing = n
        editingIsNew = false
        editingPassword = (n.password.flatMap { try? store.decrypt($0) }) ?? ""
        editingPasswordChanged = false
    }

    func commitEditing(_ n: Node) {
        var n = n
        if n.name.trimmingCharacters(in: .whitespaces).isEmpty {
            n.name = n.isFolder ? L.t("tree.newFolderName") : (n.host.isEmpty ? L.t("common.unnamed") : n.host)
        }
        if !n.isFolder && editingPasswordChanged {
            n.password = editingPassword.isEmpty ? nil : try? store.encrypt(editingPassword)
        }
        if let i = nodes.firstIndex(where: { $0.id == n.id }) {
            nodes[i] = n
        } else {
            nodes.append(n)
            if let p = n.parentId, let opened = Tree.expand(nodes, to: n.id) { nodes = opened; _ = p }
        }
        selectedId = n.id
        editing = nil
        editingPassword = ""
        save()
    }

    func cancelEditing() {
        editing = nil
        editingPassword = ""
    }

    // MARK: Clipboard

    func copyUser(_ id: String) {
        guard let n = node(id), !n.isFolder else { return }
        let user = n.domain.isEmpty ? n.username : "\(n.domain)\\\(n.username)"
        guard !user.isEmpty else { toast(L.t("toast.noUsername")); return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(user, forType: .string)
        toast(L.t("toast.usernameCopied"))
    }

    /// Copied as concealed (clipboard managers skip it) and cleared after 60 s if still there.
    func copyPassword(_ id: String) {
        guard let n = node(id), let secret = n.password, let pw = try? store.decrypt(secret) else {
            toast(L.t("toast.noPassword"))
            return
        }
        copyPasswordText(pw)
    }

    /// Plain text to the clipboard with a toast ("Address copied").
    func copyText(_ text: String, what: String) {
        guard !text.isEmpty else { toast(L.t("toast.empty", what)); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        toast(L.t("toast.copiedWhat", what))
    }

    /// A password to the clipboard: concealed, cleared after 60 s.
    func copyPasswordText(_ pw: String) {
        guard !pw.isEmpty else { toast(L.t("toast.noPassword")); return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(pw, forType: .string)
        pb.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        let count = pb.changeCount
        clipboardClear?.cancel()
        clipboardClear = Task { @MainActor in
            try? await Task.sleep(for: .seconds(60))
            if !Task.isCancelled, NSPasteboard.general.changeCount == count { NSPasteboard.general.clearContents() }
        }
        toast(L.t("toast.passwordCopied"))
    }

    // MARK: View

    /// Edit → Find: in a terminal tab its own find bar; elsewhere the search over the tree.
    func find() {
        if activeTab?.kind == .ssh, let s = Sessions.shared.ssh[activeTabId] {
            let item = NSMenuItem()
            item.tag = NSTextFinder.Action.showFindInterface.rawValue
            s.terminal.performTextFinderAction(item)
            return
        }
        focusSearch += 1
    }


    /// ⌘= / ⌘− / ⌘0: terminal text size (0 = back to 13).
    func terminalFont(_ step: Int) {
        updateSettings { s in
            let size = step == 0 ? 13 : min(max(s.int("sshFontSize") + step, 9), 28)
            s.set("sshFontSize", size)
        }
    }

    func showAbout() {
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Orkestro X",
            .applicationVersion: version
        ])
    }

    // MARK: Toasts

    func toast(_ text: String, tone: Toast.Tone = .info) {
        let t = Toast(text: text, tone: tone)
        toasts.append(t)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(tone == .error ? 6 : 2.5))
            self.toasts.removeAll { $0.id == t.id }
        }
    }

    // MARK: Tabs

    var activeTab: TabItem? { tabs.first { $0.id == activeTabId } }

    func select(tab id: String) {
        activeTabId = id
        focusRequest += 1
        if let nid = tabs.first(where: { $0.id == id })?.nodeId, renamingId == nil { reveal(nid) }
    }

    func close(tab id: String) {
        guard id != "home", let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        Sessions.shared.close(id)
        tabs.remove(at: i)
        if activeTabId == id {
            let next = tabs.indices.contains(i) ? tabs[i] : tabs.last
            activeTabId = next?.id ?? "home"
        }
        VpnController.shared.sessionEnded(id)
    }

    func closeActiveTab() {
        if activeTabId == "home" { NSApp.keyWindow?.performClose(nil) } else { close(tab: activeTabId) }
    }

    func moveTab(_ id: String, before: String?) {
        guard let from = tabs.firstIndex(where: { $0.id == id }), id != "home" else { return }
        let t = tabs.remove(at: from)
        if let before, let to = tabs.firstIndex(where: { $0.id == before }) {
            tabs.insert(t, at: max(to, 1))
        } else {
            tabs.append(t)
        }
    }

    /// Open a connection: a new tab (or the existing one unless `another`).
    func open(_ id: String, another: Bool = false) {
        guard let n = node(id), !n.isFolder else {
            if let n = node(id), n.isFolder { toggleCollapsed(n.id) }
            return
        }
        if !another, let existing = tabs.first(where: { $0.nodeId == id }) {
            select(tab: existing.id)
            return
        }
        let kind: TabItem.Kind = n.kind == .rdp ? .rdp : n.kind == .ssh ? .ssh : .files
        let tab = TabItem(id: UUID().uuidString, kind: kind, nodeId: id, title: n.name)
        tabs.append(tab)
        activeTabId = tab.id
        Sessions.shared.start(tab: tab, node: n)
        focusRequest += 1
    }

    /// Open SFTP for an SSH connection: a file tab with the same host, user and password.
    func openSftp(for id: String) {
        guard let n = node(id), n.kind == .ssh else { return }
        let tab = TabItem(id: UUID().uuidString, kind: .files, nodeId: id, title: L.t("fileTab.title", n.name))
        tabs.append(tab)
        activeTabId = tab.id
        Sessions.shared.start(tab: tab, node: n, sftp: true)
        focusRequest += 1
    }

    /// Another SSH session of a connection, starting in a folder ("Open in Terminal" in the file tab).
    func openSsh(_ id: String, startDir: String) {
        guard let n = node(id), n.kind == .ssh else { return }
        let tab = TabItem(id: UUID().uuidString, kind: .ssh, nodeId: id, title: n.name)
        tabs.append(tab)
        activeTabId = tab.id
        Sessions.shared.start(tab: tab, node: n, startDir: startDir)
        focusRequest += 1
    }

    /// Settings → Toolbar: compact (Orkestro's "small" size, the default) or regular window toolbar.
    /// Always compact now (the owner removed the switch); a stored "medium" is ignored.
    var compactToolbar: Bool { true }

    /// Open or opening connections (an ended or failed session no longer counts, as in Orkestro).
    var openNodeIds: Set<String> {
        Set(tabs.compactMap { t in
            guard let id = t.nodeId else { return nil }
            let st = Sessions.shared.status(t.id)
            return st == .closed || st == .error ? nil : id
        })
    }

    /// Open sessions that would be closed by quitting.
    var openSessionCount: Int { tabs.filter { $0.kind != .home }.count }
}

struct TreeDrop: Equatable {
    enum Position: Equatable { case before, after, into }
    var id: String
    var pos: Position
}

struct Toast: Identifiable, Equatable {
    enum Tone: Equatable { case info, error }
    let id = UUID()
    var text: String
    var tone: Tone
}

/// WindowStrip's place in the window and the sidebar's right edge (window coordinates; edge 0 =
/// the sidebar is hidden).
struct BarGeometry: Equatable {
    var x: CGFloat = 76
    var width: CGFloat = 600
    var height: CGFloat = 38
    var edge: CGFloat = 0
}

/// Where the tabs' toolbar item sits in the toolbar row, measured (window coordinates): its
/// backgrounds are drawn past its edges, up to the row's top and bottom and to the detail
/// column's left edge.
struct TabStripGeometry: Equatable {
    /// From the item's top to the row's top, and from its bottom to the row's bottom.
    var extTop: CGFloat = 5
    var extBottom: CGFloat = 5
    /// The item's and the detail column's left edges, measured at the same moment.
    var stripMinX: CGFloat = 0
    var detailMinX: CGFloat = 0
    /// From the column's left edge to the item's (the margin macOS keeps before a toolbar item):
    /// settled only while nothing moves, and kept meanwhile.
    var extLeft: CGFloat = 0
    var hoverId: String?

    mutating func settleLeft() {
        guard stripMinX > 0, detailMinX > 0 else { return }
        let v = min(24, max(0, stripMinX - detailMinX))
        if abs(v - extLeft) > 0.5 { extLeft = v }
    }
}
#endif
