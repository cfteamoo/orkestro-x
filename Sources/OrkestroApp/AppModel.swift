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
    case error(String)
    case ready
}

/// Everything the window shows. One instance for the app, used on the main thread.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    /// The Mac's name as System Settings → General → Sharing shows it: it goes into the name of
    /// the password file among the backups.
    let store = VaultStore(paths: .standard(), computerName: Host.current().localizedName)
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
    /// Whether the user wants the sidebar (`sidebarVisible` is what the split view shows now:
    /// macOS may collapse it by itself, and then it is opened again).
    var sidebarWanted = true
    /// How far the tabs' backgrounds reach past the tabs (to the row's top and bottom).
    var strip = TabStripGeometry()
    /// Where WindowStrip is and where the sidebar ends (StripView measures both at once).
    var bar = BarGeometry()

    /// The sidebar's right edge as the sidebar itself measures it (window coordinates; nil until
    /// measured): WindowStrip's fallback when the split view gave no edge.
    var sidebarMaxX: CGFloat?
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
    /// The question on screen now (one sheet of each kind at a time); see `ask`.
    var credentialAsk: CredentialAsk?
    var trustAsk: TrustAsk?
    /// Asked while another one of its kind is on screen: shown after it, in the order asked.
    @ObservationIgnored private var credentialQueue: [CredentialAsk] = []
    @ObservationIgnored private var trustQueue: [TrustAsk] = []
    var importFlow: ImportFlow?
    var exportFlow: ExportFlow?
    /// "Open Documentation" found several files: the sheet to choose one in.
    var docsChoice: DocsChoice?
    var backupError: String?

    private var clipboardClear: Task<Void, Never>?
    /// The clipboard's change count right after a password was copied (nil: none is there).
    @ObservationIgnored private var copiedPasswordCount: Int?
    /// The "not saved" notice on screen, if any.
    @ObservationIgnored private var saveErrorToast: UUID?
    /// SwiftUI's own way to open the Settings window (set by the main view).

    private init() {}

    // MARK: Start

    func start() {
        ExternalRdp.clear()
        do {
            try openVault()
        } catch {
            phase = .error(message(error))
        }
    }

    func openVault() throws {
        // The backup before a new version comes first: opening may give a file of before 0.61
        // its password, which rewrites the file and the backups.
        if store.exists { _ = try? store.backupIfNewVersion(version) }
        let status = try store.open()
        if let why = store.passwordError { Log.shared.warn("the file was not given its password: \(why)") }
        settings = store.settings
        applyLanguage()
        if status == .locked {
            phase = .locked
        } else {
            didUnlock()
        }
    }

    func unlock(_ password: String, remember: Bool? = nil) -> String? {
        do {
            try store.unlock(password: password, remember: remember)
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

    /// After the file got another password: its saved passwords are encrypted with another key
    /// now, so the connections are read again. (Without this the next save wrote the ones read
    /// before into the file, and no key opened their passwords any more — up to 0.61.)
    func passwordChanged() {
        nodes = store.nodes
        settings = store.settings
    }

    /// What the helpers' sandboxes hide: the folders of connections, backups and keys, with
    /// the backup folder chosen in Settings.
    /// Settings → Appearance → Tabs → Colors (light theme).
    var tabColors: TabColors { TabColors.current(settings) }

    var hiddenFolders: [String] {
        VaultPaths.privateFolders() + (store.chosenBackupDir.map { [$0.path] } ?? [])
    }

    /// What a start does once — the backup that is due, the look for a new version — for an app
    /// that stays open for days: called every hour and after a wake (AppMain).
    func hourly() {
        guard phase == .ready else { return }
        // "At every launch" is about launches.
        if settings.string("backupFrequency") != "launch" { runAutoBackup() }
        if settings.bool("checkUpdates"), Updates.shared.checkIsDue { Updates.shared.check(silent: true) }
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
        tabs[0].title = L.t("tabs.home")
        UserDefaults.standard.set([settings.language.rawValue], forKey: "AppleLanguages")
        // The menu bar and Settings follow the language (both are built in AppKit).
        MenuBar.install()
        SettingsWindow.shared.relabel()
    }

    func message(_ error: Error) -> String {
        if let e = error as? VaultError { return e.message }
        if let e = error as? VaultFormatError { return e.message }
        return error.localizedDescription
    }

    // MARK: Saving

    /// A failed save stays on screen until it is closed (or until a later save works) and goes
    /// into the log: missed, it would mean working on with changes that exist only in memory.
    func save() {
        do {
            try store.save(nodes: nodes, settings: settings)
            if let id = saveErrorToast {
                saveErrorToast = nil
                dismiss(toast: id)
            }
        } catch {
            let why = message(error)
            Log.shared.warn("connections file not saved: \(why)")
            if let id = saveErrorToast, toasts.contains(where: { $0.id == id }) { return }
            saveErrorToast = toast(L.t("toast.saveFailed", why), tone: .error, sticky: true)
        }
    }

    // MARK: Questions (password, server identity)

    /// Show the question, or put it in line behind the one on screen. Two connections that ask
    /// at the same moment each get their answer (one slot used to lose the first question, and
    /// its tab stayed "connecting" for good).
    func ask(_ a: CredentialAsk) {
        if credentialAsk == nil { credentialAsk = a } else { credentialQueue.append(a) }
    }

    func ask(_ a: TrustAsk) {
        if trustAsk == nil { trustAsk = a } else { trustQueue.append(a) }
    }

    /// The question on screen was answered: the next one in line takes its place.
    func credentialAnswered() {
        credentialAsk = credentialQueue.isEmpty ? nil : credentialQueue.removeFirst()
    }

    func trustAnswered() {
        trustAsk = trustQueue.isEmpty ? nil : trustQueue.removeFirst()
    }

    /// A tab was closed or connects anew: its questions are answered "no" and leave the line.
    func dropAsks(session id: String) {
        for a in credentialQueue where a.id == id { a.continuation.resume(returning: nil) }
        credentialQueue.removeAll { $0.id == id }
        for a in trustQueue where a.session == id { a.continuation.resume(returning: .reject) }
        trustQueue.removeAll { $0.session == id }
        if let a = credentialAsk, a.id == id {
            credentialAnswered()
            a.continuation.resume(returning: nil)
        }
        if let a = trustAsk, a.session == id {
            trustAnswered()
            a.continuation.resume(returning: .reject)
        }
    }

    func updateSettings(_ change: (inout OrkestroCore.Settings) -> Void) {
        var s = settings
        change(&s)
        let langChanged = s.language != settings.language
        // The lock was switched, on or off: that is what counts now, not the ten minutes.
        if s.treeDragLock != settings.treeDragLock { lockDraggingNow() }
        settings = s
        if langChanged { applyLanguage() }
        save()
    }

    // MARK: Dragging in the tree locked (Settings → Order)

    /// Rows can't be dragged now: the lock is on, and not lifted for ten minutes.
    var treeLocked: Bool { settings.treeDragLock && dragAllowedUntil == nil }
    /// The lock is lifted until then. Not saved: after a start of the app it holds again.
    private(set) var dragAllowedUntil: Date?
    /// The row beside which the notice about the lock is shown.
    var dragNotice: String?
    @ObservationIgnored private var dragAttempts = DragAttempts()
    @ObservationIgnored private var relock: Task<Void, Never>?

    /// The user tried to drag a row while the lock is on.
    func dragRefused(_ id: String) {
        guard treeLocked, dragNotice == nil, dragAttempts.refused(at: Date()) else { return }
        dragNotice = id
    }

    func allowDragging(minutes: Int) {
        dragNotice = nil
        relock?.cancel()
        dragAllowedUntil = Date().addingTimeInterval(Double(minutes) * 60)
        relock = Task { @MainActor in
            try? await Task.sleep(for: .seconds(minutes * 60))
            if !Task.isCancelled { self.lockDraggingNow() }
        }
    }

    /// The ten minutes are over, or cut short.
    func lockDraggingNow() {
        relock?.cancel()
        relock = nil
        dragAllowedUntil = nil
        treeDrop = nil
    }

    func switchDragLockOff() {
        dragNotice = nil
        updateSettings { $0.set("treeDragLock", false) }
        toast(L.t("dragLock.switchedOff"), seconds: 6)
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
        guard !treeLocked else { return }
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
        // Settings → Order → "Lock dragging in the tree".
        guard !treeLocked else { return }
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

    /// `keyboardBack`: opened with the mouse on the row's icon. That click took the keyboard into
    /// the tree; once the properties are closed it goes back to the tab on screen, where the user was
    /// working (1.2-beta7: up to now the tab had to be clicked, and keys typed before that went to the
    /// tree). Opened with ⌘O in the tree, it stays there.
    func edit(_ id: String, keyboardBack: Bool = false) {
        guard let n = node(id) else { return }
        self.keyboardBack = keyboardBack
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
            if editingPassword.isEmpty {
                n.password = nil
            } else {
                // Not encrypted = not saved: say so and keep the window open (it used to close
                // as if all was well, with the connection left without a password).
                do {
                    n.password = try store.encrypt(editingPassword)
                } catch {
                    toast(L.t("toast.passwordNotSaved", message(error)), tone: .error, sticky: true)
                    return
                }
            }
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

    @ObservationIgnored private var keyboardBack = false

    /// A sheet has closed. Told twice, by SwiftUI and by AppKit: only once the sheet has left the
    /// window can a view in it take the keyboard.
    func sheetClosed() {
        guard keyboardBack, editing == nil, MainWindow.shared.window?.attachedSheet == nil else { return }
        keyboardBack = false
        // As when the tab is chosen: the keyboard goes to it and the list selects its connection
        // again (1.2-beta9; the row whose properties were open used to stay selected, in grey).
        if activeTabId != "home" { select(tab: activeTabId) }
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
    /// "Copy Address" in the tree's menu: the address, with ":port" when the port is not the
    /// usual one (`Node.addressToCopy`).
    func copyAddress(_ id: String) {
        guard let n = node(id), !n.isFolder, !n.host.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(n.addressToCopy, forType: .string)
        toast(L.t("toast.addressCopied"))
    }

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

    /// A password to the clipboard: concealed, for this Mac only (not handed to the user's other
    /// devices by Universal Clipboard), cleared after 60 s and when the app quits.
    func copyPasswordText(_ pw: String) {
        guard !pw.isEmpty else { toast(L.t("toast.noPassword")); return }
        let pb = NSPasteboard.general
        pb.prepareForNewContents(with: .currentHostOnly)
        pb.setString(pw, forType: .string)
        pb.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        let count = pb.changeCount
        copiedPasswordCount = count
        clipboardClear?.cancel()
        clipboardClear = Task { @MainActor in
            try? await Task.sleep(for: .seconds(60))
            if !Task.isCancelled, self.copiedPasswordCount == count { self.clearCopiedPassword() }
        }
        toast(L.t("toast.passwordCopied"))
    }

    /// Remove a copied password that is still on the clipboard (after 60 s, and on quit).
    func clearCopiedPassword() {
        guard let count = copiedPasswordCount else { return }
        copiedPasswordCount = nil
        if NSPasteboard.general.changeCount == count { NSPasteboard.general.clearContents() }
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
            .applicationName: "Orkestro",
            .applicationVersion: version
        ])
    }

    // MARK: Toasts

    /// A notice in the corner: gone by itself after 2.5 s (errors 6 s), or — `sticky` — only when
    /// the user closes it.
    @discardableResult
    func toast(_ text: String, tone: Toast.Tone = .info, sticky: Bool = false, bar: Toast.Bar? = nil,
               seconds: Double? = nil) -> UUID {
        let t = Toast(text: text, tone: tone, sticky: sticky, bar: bar)
        toasts.append(t)
        if !sticky {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(seconds ?? (tone == .error ? 6 : 2.5)))
                self.toasts.removeAll { $0.id == t.id }
            }
        }
        return t.id
    }

    func dismiss(toast id: UUID) { toasts.removeAll { $0.id == id } }

    /// A notice on screen gets new text and bar (one that was closed stays closed).
    func updateToast(_ id: UUID, text: String, bar: Toast.Bar?) {
        guard let i = toasts.firstIndex(where: { $0.id == id }) else { return }
        if toasts[i].text != text { toasts[i].text = text }
        if toasts[i].bar != bar { toasts[i].bar = bar }
    }

    // MARK: Tabs

    var activeTab: TabItem? { tabs.first { $0.id == activeTabId } }

    func select(tab id: String) {
        activeTabId = id
        focusRequest += 1
        if let nid = tabs.first(where: { $0.id == id })?.nodeId, renamingId == nil { reveal(nid) }
    }

    /// Connections of the tabs closed last (for Reopen Closed Tab), newest last.
    private(set) var closedNodes: [String] = []

    /// Open the connection of the tab closed last again (⌘⇧T).
    func reopenClosedTab() {
        while let id = closedNodes.popLast() {
            if let n = node(id), !n.isFolder {
                open(id, another: true)
                return
            }
        }
    }

    func close(tab id: String) {
        // A file tab with something to lose (a transfer, a save not sent) asks first.
        if let files = Sessions.shared.files[id], !files.confirmClose() { return }
        guard id != "home", let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        if let nid = tabs[i].nodeId {
            closedNodes.append(nid)
            if closedNodes.count > 10 { closedNodes.removeFirst() }
        }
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
    /// `asAnother`: "Connect As…" — always a tab of its own, which asks for the user and the
    /// password and uses nothing saved.
    func open(_ id: String, another: Bool = false, asAnother: Bool = false) {
        guard let n = node(id), !n.isFolder else {
            if let n = node(id), n.isFolder { toggleCollapsed(n.id) }
            return
        }
        if !another, !asAnother {
            // A tab of this connection with a live session: switch to it. Only ended ones: the
            // first of them connects again, as its Reconnect button (the owner's wish, 0.88).
            let mine = tabs.filter { $0.nodeId == id }
            if let live = mine.first(where: { Sessions.shared.status($0.id).live }) {
                select(tab: live.id)
                return
            }
            if let ended = mine.first {
                select(tab: ended.id)
                // After a wrong password: asked again, not sent again (0.90).
                if Sessions.shared.wrongPassword(ended.id) {
                    Sessions.shared.enterPassword(ended.id)
                } else {
                    Sessions.shared.reconnect(ended.id)
                }
                return
            }
        }
        let kind: TabItem.Kind = n.kind == .rdp ? .rdp : n.kind == .ssh ? .ssh : .files
        let tab = TabItem(id: UUID().uuidString, kind: kind, nodeId: id, title: n.name)
        tabs.append(tab)
        activeTabId = tab.id
        Sessions.shared.start(tab: tab, node: n, asAnother: asAnother)
        focusRequest += 1
    }

    /// A tab connected as another user shows that user: "Server (user9)".
    func showUser(_ user: String, onTab id: String) {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[i].title = TabTitle.withUser(tabs[i].title, user: user)
    }

    /// The user typed for a tab opened with "Connect As…" (nil: an ordinary tab).
    private func typedUser(ofTab id: String?) -> String? {
        guard let st = id.flatMap({ Sessions.shared.states[$0] }), st.asAnother else { return nil }
        return st.oneTimeUser
    }

    /// Open SFTP for an SSH connection: a file tab with the same host, user and password.
    /// `fromTab`: the SSH tab it was asked from — connected as another user, the file tab goes
    /// as that user too.
    func openSftp(for id: String, fromTab: String? = nil) {
        guard let n = node(id), n.kind == .ssh else { return }
        let name = typedUser(ofTab: fromTab).map { TabTitle.withUser(n.name, user: $0) } ?? n.name
        let tab = TabItem(id: UUID().uuidString, kind: .files, nodeId: id, title: L.t("fileTab.title", name))
        tabs.append(tab)
        activeTabId = tab.id
        Sessions.shared.start(tab: tab, node: n, sftp: true, like: fromTab)
        focusRequest += 1
    }

    /// Another SSH session of a connection, starting in a folder ("Open in Terminal" in the file tab).
    func openSsh(_ id: String, startDir: String, fromTab: String? = nil) {
        guard let n = node(id), n.kind == .ssh else { return }
        let name = typedUser(ofTab: fromTab).map { TabTitle.withUser(n.name, user: $0) } ?? n.name
        let tab = TabItem(id: UUID().uuidString, kind: .ssh, nodeId: id, title: name)
        tabs.append(tab)
        activeTabId = tab.id
        Sessions.shared.start(tab: tab, node: n, startDir: startDir, like: fromTab)
        focusRequest += 1
    }

    /// Settings → Appearance → Tabs → Size → Compact: the window has no toolbar, so its title bar
    /// row is as tall as macOS makes a plain title bar (a title bar accessory can't make it
    /// taller); the tabs are in one capsule, as Finder's and TextEdit's. The window buttons stay
    /// where macOS puts them (the owner's choice, 0.75). Not checked on a Mac.
    var compactTabs: Bool { settings.string("tabSize") == "compact" }

    /// Open or opening connections (an ended or failed session no longer counts, as in Orkestro).
    var openNodeIds: Set<String> {
        Set(tabs.compactMap { t in
            guard let id = t.nodeId else { return nil }
            return Sessions.shared.status(t.id).live ? id : nil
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
    /// Stays until the user closes it.
    var sticky = false
    /// A progress bar under the text: filled to a fraction, or moving without one.
    enum Bar: Equatable { case fraction(Double), busy }
    var bar: Bar?
}

/// WindowStrip's place in the window and the sidebar's right edge (window coordinates; edge 0 =
/// the sidebar is hidden).
struct BarGeometry: Equatable {
    var x: CGFloat = 76
    var width: CGFloat = 600
    var height: CGFloat = 38
    var edge: CGFloat = 0
}

/// How far the tabs' backgrounds are drawn past the 28 pt tabs: up to the title bar row's top and
/// bottom, and to the left of the first tab (0: it starts at the sidebar's edge).
struct TabStripGeometry: Equatable {
    var extTop: CGFloat = 5
    var extBottom: CGFloat = 5
    var extLeft: CGFloat = 0
    var hoverId: String?
}
#endif
