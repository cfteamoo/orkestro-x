#if os(macOS)
import AppKit
import OrkestroCore
import SwiftTerm
import SwiftUI

/// An SSH terminal session: libssh2 shell ↔ SwiftTerm view.
@MainActor
final class SshSession: NSObject, TerminalViewDelegate {
    let state: SessionState
    let terminal: TerminalView
    private var conn: SshConnection?
    private var shell: SshShell?
    private(set) var cols = 80
    private(set) var rows = 24
    /// Text after a disconnect: shown in a bar, the screen stays.
    var endedBar = false
    /// The session has worked once: from then on a reconnect keeps the terminal and its text in
    /// view, with a slim bar over it (as in Orkestro), instead of the connecting screen.
    var everReady = false

    init(state: SessionState) {
        self.state = state
        terminal = TerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500), font: nil)
        super.init()
        terminal.terminalDelegate = self
        applySettings()
    }

    func applySettings() {
        let s = AppModel.shared.settings
        terminal.font = NSFont.monospacedSystemFont(ofSize: CGFloat(s.int("sshFontSize")), weight: .regular)
        terminal.optionAsMetaKey = s.bool("sshOptionMeta")
        terminal.changeScrollback(s.int("sshScrollback"))
        let theme = state.node.option("termTheme") ?? s.string("terminalTheme")
        let dark: Bool
        switch theme {
        case "dark": dark = true
        case "light": dark = false
        default:
            let appTheme = s.string("theme")
            dark = appTheme == "dark" || (appTheme == "system" && NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        }
        terminal.nativeBackgroundColor = dark ? NSColor(white: 0.11, alpha: 1) : .white
        terminal.nativeForegroundColor = dark ? NSColor(white: 0.9, alpha: 1) : NSColor(white: 0.1, alpha: 1)
        // Caret as in Orkestro: light grey on dark, near-black on light (not the accent color).
        terminal.caretColor = dark ? NSColor(white: 0.9, alpha: 1) : NSColor(white: 0.1, alpha: 1)
    }

    func connect(_ creds: Credentials, quickFail: Bool) async throws {
        close()
        let n = state.node
        let c = SshConnection(label: "ssh-\(state.id.prefix(8))")
        conn = c
        let timeout: TimeInterval = quickFail ? 8 : 15
        let key: HostKey? = try await onQueue(c) {
            try c.connect(host: n.host, port: n.port, timeout: timeout, password: creds.password)
            return c.hostKey
        }
        let on = n.onOff("hostKeyCheck") ?? AppModel.shared.settings.bool("sshHostKeyCheck")
        if let key {
            let entry = TrustEntry(kind: .ssh, host: n.host, port: n.port, fingerprint: key.fingerprint, keyType: key.type,
                                   savedAt: ISO8601DateFormatter().string(from: Date()))
            guard await Sessions.shared.checkTrust(entry, enabled: on, session: state.id) else { throw SshError.hostKeyRejected }
        } else if on {
            // The check is on and the server's key could not be read: there is nothing to check,
            // so no connection (it used to go on unchecked).
            throw SshError.hostKeyRejected
        }
        let (cols, rows) = (self.cols, self.rows)
        let sh = SshShell(conn: c)
        try await onQueue(c) {
            try c.authenticate(user: creds.user, password: creds.password)
            try sh.open(cols: cols, rows: rows)
        }
        shell = sh
        everReady = true
        let tid = state.id
        sh.onData = { [weak self] data in
            let bytes = [UInt8](data)
            DispatchQueue.main.async { self?.terminal.feed(byteArray: bytes[...]) }
        }
        let me = ObjectIdentifier(sh)
        sh.onClose = { [weak self] reason in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // Only the current connection may end the tab: a dropped one can report its
                    // end late, after Reconnect has brought up a new one (the bar then stayed).
                    guard let self, let cur = self.shell, ObjectIdentifier(cur) == me else { return }
                    Sessions.shared.ended(tid, error: reason.flatMap { $0.isEmpty ? nil : $0 })
                }
            }
        }
        if endedBar { terminal.feed(text: "\r\n" + L.t("session.reconnectedLine") + "\r\n") }
        endedBar = false
        // Never typed with a control character in it (see FilesSession.openTerminal).
        if let dir = state.startDir, !RemotePath.hasControlCharacters(dir) {
            // Single quotes keep spaces and $ as they are; a ' inside becomes '\''.
            let quoted = "'" + dir.replacingOccurrences(of: "'", with: "'\\''") + "'"
            sh.write(Data("cd \(quoted)\n".utf8))
        }
        c.queue.async { sh.run() }
        Log.shared.info("ssh \(n.host):\(n.port) session \(tid.prefix(8)) connected")
    }

    private func onQueue<T: Sendable>(_ c: SshConnection, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            c.queue.async {
                do { cont.resume(returning: try work()) } catch let e as SshError {
                    cont.resume(throwing: ConnectError(message: e.message, noAnswer: e.noAnswer))
                } catch { cont.resume(throwing: error) }
            }
        }
    }

    func close() {
        shell?.stop()
        // The goodbye to the server waits a second at most (it may be gone with its VPN).
        if let c = conn {
            c.queue.async {
                c.setTimeout(1)
                c.closeNow()
            }
        }
        shell = nil
        conn = nil
    }

    // MARK: TerminalViewDelegate

    nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        MainActor.assumeIsolated {
            cols = newCols
            rows = newRows
            shell?.resize(cols: newCols, rows: newRows)
        }
    }

    nonisolated func setTerminalTitle(source: TerminalView, title: String) {}
    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        MainActor.assumeIsolated { cwd = directory }
    }

    nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
        MainActor.assumeIsolated { shell?.write(Data(data)) }
    }

    nonisolated func scrolled(source: TerminalView, position: Double) {}

    nonisolated func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        if let u = URL(string: link), ["http", "https"].contains(u.scheme?.lowercased() ?? "") {
            DispatchQueue.main.async { NSWorkspace.shared.open(u) }
        }
    }

    nonisolated func bell(source: TerminalView) { NSSound.beep() }

    nonisolated func clipboardCopy(source: TerminalView, content: Data) {
        let s = String(decoding: content, as: UTF8.self)
        DispatchQueue.main.async {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(s, forType: .string)
        }
    }

    nonisolated func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

    /// The shell's current folder when it reports it (OSC 7), for "Open SFTP" here.
    var cwd: String?
}

/// The terminal tab: the terminal view, or the connecting / ended screen over it.
struct TerminalTab: View {
    @Environment(AppModel.self) private var model
    let tabId: String

    var body: some View {
        let st = Sessions.shared.state(tabId)
        let worked = Sessions.shared.ssh[tabId]?.everReady == true
        let status = st?.status
        ZStack(alignment: .top) {
            // Once the session has worked, its state shows in a slim bar above the terminal, which
            // it pushes down: the text stays in view while it reconnects or after it ended.
            VStack(spacing: 0) {
                if worked, let st {
                    if status == .connecting {
                        ReconnectingBar(state: st)
                    } else if status == .closed || status == .error {
                        EndedBar(state: st)
                    }
                }
                if let s = Sessions.shared.ssh[tabId] {
                    TerminalHost(session: s, focusRequest: model.activeTabId == tabId ? model.focusRequest : -1)
                        .padding(6)
                        .background(Color(nsColor: s.terminal.nativeBackgroundColor), ignoresSafeAreaEdges: [])
                }
            }
            // The first connection (or a first one that failed): the connecting screen.
            if !worked, let st, st.status == .connecting || st.status == .error {
                ConnectingOverlay(state: st)
            }
        }
        .onChange(of: model.settings) { Sessions.shared.ssh[tabId]?.applySettings() }
    }
}

struct TerminalHost: NSViewRepresentable {
    let session: SshSession

    /// Exactly the room it gets: the terminal kept its old height under the "ended" bar, and
    /// macOS sent clicks on the tabs (over which it then reached) to it.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TerminalView, context: Context) -> CGSize? {
        guard let w = proposal.width, let h = proposal.height else { return nil }
        return CGSize(width: w, height: h)
    }
    let focusRequest: Int

    func makeNSView(context: Context) -> TerminalView { session.terminal }

    func updateNSView(_ v: TerminalView, context: Context) {
        guard focusRequest >= 0 else { return }
        DispatchQueue.main.async {
            if v.window?.attachedSheet == nil { v.window?.makeFirstResponder(v) }
        }
    }
}

/// An RDP or file tab after a disconnect: centred over the tab, as in Orkestro — the title, the
/// error if there is one, Reconnect and Close.
struct EndedCenter: View {
    let state: SessionState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Shown after the tab has worked: always "ended"; the cause is under it.
            Text(L.t("session.ended"))
                .font(.system(size: 17, weight: .semibold))
            if let e = state.error, !e.isEmpty {
                Text(e).font(.system(size: 13)).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let d = state.details, !d.isEmpty, state.status == .error {
                Text(d).font(.system(size: 11)).foregroundStyle(.tertiary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button(L.t("session.reconnect")) { Sessions.shared.reconnect(state.id) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                Button(L.t("session.close")) { AppModel.shared.close(tab: state.id) }
            }
            .controlSize(.large)
        }
        .frame(maxWidth: 440, alignment: .leading)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DialogColors.page, ignoresSafeAreaEdges: [])
    }
}

/// An SSH tab that has worked, while it reconnects: "Reconnecting…" (and the VPN step, if any)
/// in a slim bar, the terminal and its text under it.
struct ReconnectingBar: View {
    let state: SessionState

    var body: some View {
        let vpn = VpnController.shared.steps[state.id]
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(L.t("session.reconnecting"))
            if let v = vpn, !v.done {
                Text(L.t("session.vpnStep", v.name.vpnShown)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button(L.t("session.close")) { AppModel.shared.close(tab: state.id) }
        }
        .padding(10)
        .background(.regularMaterial)
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// An SSH tab after a disconnect: the terminal text stays, a bar at the top offers Reconnect.
struct EndedBar: View {
    let state: SessionState

    var body: some View {
        HStack {
            Image(systemName: state.status == .error ? "exclamationmark.triangle" : "bolt.horizontal.circle")
            VStack(alignment: .leading, spacing: 1) {
                Text(state.error ?? L.t("session.ended")).lineLimit(2)
                // The library's own words, small, for diagnosis.
                if let d = state.details, !d.isEmpty {
                    Text(d).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1).textSelection(.enabled)
                }
            }
            Spacer()
            Button(L.t("session.reconnect")) {
                Sessions.shared.ssh[state.id]?.endedBar = true
                Sessions.shared.reconnect(state.id)
            }
            .keyboardShortcut(.defaultAction)
            Button(L.t("session.close")) { AppModel.shared.close(tab: state.id) }
        }
        .padding(10)
        .background(.regularMaterial)
        .overlay(alignment: .bottom) { Divider() }
    }
}
#endif
