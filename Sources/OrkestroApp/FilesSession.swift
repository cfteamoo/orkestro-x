#if os(macOS)
import AppKit
import Observation
import OrkestroCore
import Security
import UniformTypeIdentifiers

/// A file tab's session: SFTP (on an SSH connection or an FTP/SFTP one) or FTP/FTPS.
/// Browsing state for the view, transfers, open/edit. Behaviour as in Orkestro's FilesView.
@MainActor
@Observable
final class FilesSession {
    let state: SessionState
    let isSftp: Bool

    private(set) var engine: FilesEngine?
    private(set) var path: String?
    private(set) var back: [String] = []
    private(set) var forward: [String] = []
    private(set) var entries: [RemoteEntry] = []
    private(set) var loading = false
    private(set) var error: String?
    var showHidden = AppModel.shared.settings.bool("filesShowHidden")
    var selection = Set<String>()
    /// Rows of the transfer list, oldest first.
    private(set) var transfers: [TransferInfo] = []
    /// Files opened for editing: the tab's, not the connection's, so a reconnect loses no save.
    @ObservationIgnored private lazy var edited: EditedFiles = EditedFiles(tmpRoot: FilesSession.tmpRoot) { [weak self] notice in
        Task { @MainActor in self?.tell(notice) }
    }
    /// The notice on screen about a file whose save is not on the server.
    @ObservationIgnored private var editNotices: [URL: UUID] = [:]
    /// Names already in the folder, waiting for Replace / Skip.
    var clash: Clash?
    var prompt: Prompt?

    struct Clash: Identifiable {
        let id = UUID()
        var urls: [URL]
        var names: [String]
        var dir: String
    }

    struct Prompt: Identifiable {
        enum Kind { case mkdir, rename, chmod }
        let id = UUID()
        var kind: Kind
        var entry: RemoteEntry?
        var value: String
        var error: String?
    }

    init(state: SessionState, sftp: Bool) {
        self.state = state
        isSftp = sftp
    }

    private static var tmpRoot: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Orkestro Files", isDirectory: true)
    }

    // MARK: connect

    func connect(_ creds: Credentials, quickFail: Bool) async throws {
        close()
        let n = state.node
        let settings = AppModel.shared.settings
        let timeout: TimeInterval = quickFail ? 8 : 15
        let startDir = n.kind == .ftp && !n.startDir.isEmpty ? n.startDir : nil
        let sid = state.id
        // The connection lives in a helper process of its own. Local files are read and written
        // here, in the app; the helper only moves their bytes.
        let backend: FileBackend
        let host = n.host, port = n.port
        do {
            if isSftp {
                let check = n.onOff("hostKeyCheck") ?? settings.bool("sshHostKeyCheck")
                let start = NetStart(kind: .sftp, host: host, port: port, user: creds.user, password: creds.password,
                                     startDir: startDir, timeout: timeout, hidden: AppModel.shared.hiddenFolders)
                backend = try await RemoteBackend.connect(executable: SshSession.helperURL, start: start, trustKey: { key in
                    // The check is on and the key could not be read: no connection.
                    guard let key else { return !check }
                    let entry = TrustEntry(kind: .ssh, host: host, port: port, fingerprint: key.fingerprint, keyType: key.type,
                                           savedAt: ISO8601DateFormatter().string(from: Date()))
                    return await Sessions.shared.checkTrust(entry, enabled: check, session: sid)
                })
            } else {
                let enc = n.encryption
                let check = enc != FtpEncryption.none && (n.onOff("certCheck") ?? settings.bool("ftpsCertCheck"))
                let start = NetStart(kind: .ftp, host: host, port: port, user: creds.user, password: creds.password,
                                     startDir: startDir, encryption: enc.rawValue, certCheck: check, timeout: timeout,
                                     hidden: AppModel.shared.hiddenFolders)
                backend = try await RemoteBackend.connect(
                    executable: SshSession.helperURL, start: start, trustKey: { _ in true },
                    trustCertificate: { cert in await FilesSession.trustCertificate(cert, host: host, port: port, session: sid) })
            }
        } catch let e as NetFailure {
            throw ConnectError(message: e.message, noAnswer: e.noAnswer)
        } catch {
            throw ConnectError(message: error.filesMessage)
        }

        let tid = state.id
        Self.syncParallel()
        backend.onLost = { _ in
            Task { @MainActor in Sessions.shared.ended(tid, error: L.t("files.err.lost")) }
        }
        let e = FilesEngine(backend: backend, tmpRoot: Self.tmpRoot, parallel: { FilesSession.parallelSetting() }) { [weak self] info in
            Task { @MainActor in self?.update(info) }
        }
        engine = e
        let home: String
        do {
            home = try await e.home()
        } catch {
            close()
            throw ConnectError(message: error.filesMessage)
        }
        // Saves made while there was no connection go now.
        edited.attach(e)
        // Reconnect keeps the folder on screen.
        await load(path ?? home)
        Log.shared.info("files \(isSftp ? "sftp" : "ftp") \(n.host):\(n.port) session \(tid.prefix(8)) ready")
    }

    /// "Transfers at a time", readable from the transfer threads (set on the main thread).
    nonisolated(unsafe) static var parallel = 1

    nonisolated static func parallelSetting() -> Int { parallel }

    static func syncParallel() { parallel = min(4, max(1, AppModel.shared.settings.int("filesParallel"))) }

    /// FTPS certificate (check on): a certificate from a trusted authority for this address passes
    /// silently; otherwise the trust sheet asks.
    nonisolated static func trustCertificate(_ cert: TlsCertificate, host: String, port: Int, session: String? = nil) async -> Bool {
        if systemTrusts(cert, host: host) { return true }
        let entry = TrustEntry(kind: .tls, host: host, port: port, fingerprint: cert.fingerprint,
                               subject: cert.subject, issuer: cert.issuer, validTo: validTo(cert),
                               savedAt: ISO8601DateFormatter().string(from: Date()))
        let why = TrustReason(der: cert.chain.first, host: host)
        return await Sessions.shared.checkTrust(entry, enabled: true, session: session, why: why)
    }

    /// Does the chain lead to an authority macOS trusts, with the address matching?
    nonisolated static func systemTrusts(_ cert: TlsCertificate, host: String) -> Bool {
        let certs = cert.chain.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        guard !certs.isEmpty else { return false }
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates(certs as CFArray, SecPolicyCreateSSL(true, host as CFString), &trust) == errSecSuccess,
              let trust
        else { return false }
        return SecTrustEvaluateWithError(trust, nil)
    }

    nonisolated static func validTo(_ cert: TlsCertificate) -> String? {
        guard let der = cert.chain.first, let c = SecCertificateCreateWithData(nil, der as CFData),
              let values = SecCertificateCopyValues(c, [kSecOIDX509V1ValidityNotAfter] as CFArray, nil) as? [String: Any],
              let entry = values[kSecOIDX509V1ValidityNotAfter as String] as? [String: Any],
              let num = entry[kSecPropertyKeyValue as String] as? NSNumber
        else { return nil }
        let date = Date(timeIntervalSinceReferenceDate: num.doubleValue)
        return ISO8601DateFormatter().string(from: date)
    }

    func close() {
        // First: what the closing connection cuts off is sent again after a reconnect.
        edited.attach(nil)
        engine?.close()
        engine = nil
        for t in transfers where !t.finished { TransferProgress.shared.finish(t.id) }
    }

    /// The connection dropped; the tab stays and may connect again.
    func connectionLost() { edited.attach(nil) }

    /// The tab is closed for good: the local copies go too.
    func finish() {
        edited.close()
        for id in editNotices.values { AppModel.shared.dismiss(toast: id) }
        editNotices.removeAll()
    }

    /// What closing the tab now would lose: transfers that are running, saves of edited files
    /// that are not on the server. nil: nothing.
    var closeWarning: String? {
        var lines: [String] = []
        let moving = transfers.filter { !$0.finished && !($0.purpose == .edit && $0.direction == .up) }.count
        if moving > 0 { lines.append(L.t("fileTab.closeMoving", moving)) }
        let unsent = edited.unsent
        if !unsent.isEmpty { lines.append(L.t("fileTab.closeUnsent", unsent.joined(separator: ", "))) }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// Asked before the tab is closed, only when something would be lost.
    func confirmClose() -> Bool {
        guard let warning = closeWarning else { return true }
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = L.t("fileTab.closeQuestion", state.node.name)
        a.informativeText = warning
        a.addButton(withTitle: L.t("tabs.close"))
        a.addButton(withTitle: L.t("common.cancel"))
        a.buttons[0].hasDestructiveAction = true
        return a.runModal() == .alertFirstButtonReturn
    }

    /// A save that did not reach the server stays on screen until it does (or its cross is
    /// pressed) — and is a notice of macOS while another program is in front: the user is in
    /// the editor then.
    private func tell(_ n: EditedFiles.Notice) {
        // The tab was closed meanwhile.
        guard Sessions.shared.files[state.id] === self else { return }
        let model = AppModel.shared
        if let old = editNotices.removeValue(forKey: n.file) { model.dismiss(toast: old) }
        let server = state.node.name
        let text: String
        switch n.kind {
        case .sent:
            model.toast(L.t("fileTab.editSent", n.name, server))
            return
        case .waiting:
            text = L.t("fileTab.editWaiting", n.name, server)
        case .failed(let why):
            text = L.t("fileTab.editFailed", n.name, server, why)
        }
        editNotices[n.file] = model.toast(text, tone: .error, sticky: true)
        if !NSApp.isActive {
            // One per file: a later one takes the place of the earlier.
            TransferProgress.systemNotice(L.t("fileTab.editNotSent"), text, id: "edit-" + n.file.path)
        }
    }

    // MARK: browsing

    func load(_ p: String, keepSelection: Bool = false) async {
        guard let engine else { return }
        loading = true
        do {
            let list = try await engine.list(p)
            entries = list
            path = p
            error = nil
            if !keepSelection { selection = [] } else { selection = selection.filter { n in list.contains { $0.name == n } } }
        } catch {
            self.error = L.t("fileTab.error", error.filesMessage)
            if path == nil { path = p }
        }
        loading = false
    }

    func go(_ p: String) {
        if let cur = path, cur != p {
            back.append(cur)
            forward = []
        }
        Task { await load(p) }
    }

    func goBack() {
        guard let p = back.popLast(), let cur = path else { return }
        forward.insert(cur, at: 0)
        Task { await load(p) }
    }

    func goForward() {
        guard !forward.isEmpty, let cur = path else { return }
        let p = forward.removeFirst()
        back.append(cur)
        Task { await load(p) }
    }

    func goUp() {
        guard let p = path, p != "/" else { return }
        go(RemotePath.parent(p))
    }

    func refresh() {
        guard let p = path else { return }
        Task { await load(p, keepSelection: true) }
    }

    func full(_ e: RemoteEntry) -> String { RemotePath.join(path ?? "/", e.name) }

    var selectedEntries: [RemoteEntry] { entries.filter { selection.contains($0.name) } }

    func entry(_ name: String) -> RemoteEntry? { entries.first { $0.name == name } }

    private func toastError(_ error: Error) {
        AppModel.shared.toast(L.t("fileTab.error", error.filesMessage), tone: .error)
    }

    // MARK: actions

    /// Double click / Enter: a folder opens; a file is edited or downloaded (setting).
    func activate(_ e: RemoteEntry) {
        if e.isDirLike { return go(full(e)) }
        if e.kind == .link && e.linkTo == nil, let engine {
            // A link the server couldn't resolve: try it as a folder first.
            let p = full(e)
            Task {
                // A download may ask for its folder.
                if (try? await engine.list(p)) != nil { go(p) } else { await outsideTask { self.activateFile(e) } }
            }
            return
        }
        activateFile(e)
    }

    private func activateFile(_ e: RemoteEntry) {
        let mode = AppModel.shared.settings.string("filesDoubleClick")
        if mode == "download" || (mode == "auto" && RemoteFiles.isBinary(e.name)) {
            download([e])
        } else {
            open(e, edit: true)
        }
    }

    func download(_ list: [RemoteEntry]) {
        guard let engine, !list.isEmpty else { return }
        guard let dest = Self.downloadFolder() else { return }
        let items = list.map { (path: full($0), entry: $0) }
        engine.download(items, to: dest)
    }

    /// Where downloads go: Downloads, the chosen folder, or asked each time (nil = canceled).
    static func downloadFolder() -> URL? {
        let s = AppModel.shared.settings
        var dest = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
        let custom = s.string("filesDownloadDir")
        if s.string("filesDownloadMode") == "custom", !custom.isEmpty, FileManager.default.fileExists(atPath: custom) {
            dest = URL(fileURLWithPath: custom, isDirectory: true)
        }
        if s.string("filesDownloadMode") == "ask" {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.directoryURL = dest
            panel.prompt = L.t("fileTab.menu.download")
            guard panel.runModal() == .OK, let u = panel.url else { return nil }
            dest = u
        }
        return dest
    }

    /// Upload; names already in the folder follow the setting ("ask" shows the clash sheet).
    func upload(_ urls: [URL], decision: String? = nil) {
        guard let engine, let dir = path, !urls.isEmpty else { return }
        let mode = decision ?? AppModel.shared.settings.string("filesConflict")
        if mode == "replace" {
            engine.upload(urls, to: dir)
            return
        }
        Task {
            do {
                let names = urls.map(\.lastPathComponent)
                let taken = try await engine.existing(names, in: dir)
                if !taken.isEmpty && mode == "ask" {
                    clash = Clash(urls: urls, names: taken, dir: dir)
                    return
                }
                let rest = urls.filter { !taken.contains($0.lastPathComponent) }
                if !rest.isEmpty { engine.upload(rest, to: dir) }
            } catch {
                toastError(error)
            }
        }
    }

    func resolveClash(_ c: Clash, replace: Bool) {
        clash = nil
        guard let engine else { return }
        let list = replace ? c.urls : c.urls.filter { !c.names.contains($0.lastPathComponent) }
        if !list.isEmpty { engine.upload(list, to: c.dir) }
    }

    func pickAndUpload() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = L.t("fileTab.upload").replacingOccurrences(of: "…", with: "")
        guard panel.runModal() == .OK else { return }
        upload(panel.urls)
    }

    /// Download to a temporary folder and open it; editing uploads every save back.
    func open(_ e: RemoteEntry, edit: Bool) {
        guard let engine else { return }
        let remote = full(e)
        Task {
            do {
                let local = try await engine.fetchForOpening(remote, entry: e, edit: edit, into: edit ? edited.folder : nil)
                // Before the editor opens: its first save may come at once.
                if edit { edited.watch(local: local, remote: remote, name: e.name) }
                try await Self.openLocal(local, edit: edit)
            } catch let err as FilesError where err == .canceled {
                return
            } catch {
                toastError(error)
            }
        }
    }

    /// In its default app, or (edit) in the chosen editor / the text editor of macOS.
    static func openLocal(_ url: URL, edit: Bool) async throws {
        let ws = NSWorkspace.shared
        guard edit else {
            if !ws.open(url) { throw FilesError.local(url.lastPathComponent) }
            return
        }
        let chosen = AppModel.shared.settings.string("filesEditor")
        let app = !chosen.isEmpty && FileManager.default.fileExists(atPath: chosen)
            ? URL(fileURLWithPath: chosen)
            : ws.urlForApplication(toOpen: UTType.plainText)
        guard let app else {
            if !ws.open(url) { throw FilesError.local(url.lastPathComponent) }
            return
        }
        _ = try await ws.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    func remove(_ list: [RemoteEntry]) {
        guard let engine, !list.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = list.count == 1 ? L.t("fileTab.confirmDelete", "“\(list[0].name)”") : L.t("fileTab.confirmDeleteMany", list.count)
        alert.alertStyle = .warning
        alert.addButton(withTitle: L.t("fileTab.menu.delete"))
        alert.addButton(withTitle: L.t("common.cancel"))
        alert.buttons[0].hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let items = list.map { (path: full($0), isDir: $0.kind == .dir) }
        Task {
            do { try await engine.remove(items) } catch { toastError(error) }
            refresh()
        }
    }

    func runPrompt() {
        guard var p = prompt, let engine, let dir = path else { return }
        // Whole characters, as an upload's names (RemoteFiles.nameOnServer): a name pasted from
        // Finder may have «й» in two parts.
        let v = p.value.trimmingCharacters(in: .whitespaces).precomposedStringWithCanonicalMapping
        // Checked here, before anything goes to the server.
        var mode: UInt?
        if p.kind == .chmod {
            mode = RemoteFiles.parseOctal(v)
            if mode == nil {
                p.error = L.t("fileTab.permsInvalid")
                prompt = p
                return
            }
        } else if !RemoteFiles.validName(v) {
            p.error = L.t("fileTab.invalidName")
            prompt = p
            return
        }
        let kind = p.kind
        let target = p.entry.map(full)
        let asked = p
        let newMode = mode
        Task {
            do {
                switch kind {
                case .chmod:
                    if let target, let newMode { try await engine.chmod(target, mode: newMode) }
                case .mkdir:
                    try await engine.mkdir(RemotePath.join(dir, v))
                    selection = [v]
                case .rename:
                    if let target { try await engine.rename(target, to: RemotePath.join(dir, v)) }
                    selection = [v]
                }
                prompt = nil
                await load(dir, keepSelection: true)
            } catch {
                var shown = asked
                shown.error = L.t("fileTab.error", error.filesMessage)
                prompt = shown
            }
        }
    }

    func copyPath(_ e: RemoteEntry) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(full(e), forType: .string)
        AppModel.shared.toast(L.t("fileTab.pathCopied"))
    }

    /// "Open in Terminal": another SSH session of the same connection, in that folder.
    var canTerminal: Bool { AppModel.shared.node(state.node.id)?.kind == .ssh }

    /// The folder's name is typed into the new terminal (`cd '…'`). A name with a line break or
    /// another control character would end that command and run the rest of the name as one of
    /// its own — and anyone who can create a folder on the server can make such a name.
    func openTerminal(_ dir: String) {
        guard !RemotePath.hasControlCharacters(dir) else {
            AppModel.shared.toast(L.t("fileTab.badPath"), tone: .error)
            return
        }
        AppModel.shared.openSsh(state.node.id, startDir: dir, fromTab: state.id)
    }

    // MARK: transfers

    private func update(_ info: TransferInfo) {
        if let i = transfers.firstIndex(where: { $0.id == info.id }) {
            let wasDone = transfers[i].finished
            if wasDone && !info.finished { return } // a late progress event
            transfers[i] = info
            if !wasDone && info.finished { finished(info) }
        } else {
            transfers.append(info)
            if info.finished { finished(info) }
        }
        TransferProgress.shared.update(info, session: state.id)
    }

    private func finished(_ info: TransferInfo) {
        // An upload into the folder on screen: show the new files.
        if info.state == .done && info.direction == .up && info.purpose == .normal && info.target == path { refresh() }
        if info.state == .done && info.direction == .down && info.purpose == .normal, let local = info.local {
            // Downloads bounce the Downloads stack in the Dock, like Safari.
            DistributedNotificationCenter.default().post(name: .init("com.apple.DownloadFileFinished"), object: local.path)
        }
    }

    func cancel(_ id: UUID) { engine?.cancel(id) }

    func clearFinished() {
        transfers.removeAll { $0.finished }
    }
}

extension RemoteEntry {
    // Sort values for the table columns (the real order comes from RemoteFiles.sorted).
    var sortName: String { name }
    var sortTime: Double { mtime?.timeIntervalSince1970 ?? 0 }
    var sortPerms: String { perms ?? "" }
    var sortOwner: String { owner ?? "" }
}
#endif
