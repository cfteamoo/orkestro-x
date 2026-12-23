#if os(macOS)
import AppKit
import OrkestroCore
import SwiftTerm
import SwiftUI

/// An SSH terminal session: the shell (libssh2, in a network helper process) ↔ SwiftTerm view.
@MainActor
final class SshSession: NSObject, TerminalViewDelegate {
    let state: SessionState
    let terminal: TerminalView
    private var shell: RemoteShell?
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
        applyColors()
    }

    /// The colours alone: also when macOS switches between light and dark by itself.
    func applyColors() {
        let s = AppModel.shared.settings
        let theme = state.node.option("termTheme") ?? s.string("terminalTheme")
        let dark: Bool
        switch theme {
        case "dark": dark = true
        case "light": dark = false
        default:
            let appTheme = s.string("theme")
            dark = appTheme == "dark" || (appTheme == "system" && NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        }
        let background: NSColor = dark ? NSColor(white: 0.11, alpha: 1) : .white
        terminal.nativeBackgroundColor = background
        state.terminalBackground = background
        terminal.nativeForegroundColor = dark ? NSColor(white: 0.9, alpha: 1) : NSColor(white: 0.1, alpha: 1)
        // Caret as in Orkestro: light grey on dark, near-black on light (not the accent color).
        terminal.caretColor = dark ? NSColor(white: 0.9, alpha: 1) : NSColor(white: 0.1, alpha: 1)
    }

    /// The network helper inside the app: SSH, SFTP and FTP run in it, one process per tab.
    nonisolated static var helperURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/orkestro-ssh-ftp-helper")
    }

    func connect(_ creds: Credentials, quickFail: Bool) async throws {
        close()
        let n = state.node
        let timeout: TimeInterval = quickFail ? 8 : 15
        let on = n.onOff("hostKeyCheck") ?? AppModel.shared.settings.bool("sshHostKeyCheck")
        let host = n.host, port = n.port, sid = state.id
        // The connection lives in a helper process of its own; the terminal talks to it.
        let sh = RemoteShell()
        shell = sh
        let start = NetStart(kind: .ssh, host: host, port: port, user: creds.user, password: creds.password,
                             timeout: timeout, cols: cols, rows: rows, hidden: AppModel.shared.hiddenFolders)
        do {
            try await sh.connect(executable: Self.helperURL, start: start) { key in
                // The check is on and the server's key could not be read: there is nothing to
                // check, so no connection.
                guard let key else { return !on }
                let entry = TrustEntry(kind: .ssh, host: host, port: port, fingerprint: key.fingerprint, keyType: key.type,
                                       savedAt: ISO8601DateFormatter().string(from: Date()))
                return await Sessions.shared.checkTrust(entry, enabled: on, session: sid)
            }
        } catch let e as NetFailure {
            if shell === sh { shell = nil }
            throw ConnectError(message: e.message, noAnswer: e.noAnswer)
        }
        // Closed, or connected anew, while this one was being made.
        guard shell === sh else {
            sh.stop()
            throw ConnectError(message: L.t("session.ended"))
        }
        everReady = true
        let tid = state.id
        sh.onData = { [weak self, weak sh] data in
            let bytes = [UInt8](data)
            DispatchQueue.main.async {
                self?.terminal.feed(byteArray: bytes[...])
                // The helper reads on from the server only as fast as the terminal shows.
                sh?.shown(bytes.count)
            }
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
        Log.shared.info("ssh \(n.host):\(n.port) session \(tid.prefix(8)) connected")
    }

    func close() {
        // The helper says goodbye to the server (a second at most) and ends; nothing here waits.
        shell?.stop()
        shell = nil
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
    @Environment(\.colorScheme) private var scheme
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
                        .background(Color(nsColor: s.state.terminalBackground), ignoresSafeAreaEdges: [])
                }
            }
            // The first connection (or a first one that failed): the connecting screen.
            if !worked, let st, st.status == .connecting || st.status == .error {
                ConnectingOverlay(state: st)
            }
        }
        .onChange(of: model.settings) { Sessions.shared.ssh[tabId]?.applySettings() }
        // Dark in the evening, light in the morning (macOS, "Auto"): the terminal goes with the
        // app at once, not with the next change of a setting.
        .onChange(of: scheme) { Sessions.shared.ssh[tabId]?.applyColors() }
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

    /// Return: only for the tab on screen (the others are there too, unseen).
    private var returnKey: KeyboardShortcut? { AppModel.shared.activeTabId == state.id ? .defaultAction : nil }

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
                // A wrong password (it was changed while the session was away): "Reconnect" would
                // only send it again, as on the connecting screen.
                if Sessions.shared.wrongPassword(state.id) {
                    Button(L.t("session.enterPassword")) { Sessions.shared.enterPassword(state.id) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(returnKey)
                    Button(L.t("session.reconnect")) { Sessions.shared.reconnect(state.id) }
                } else {
                    Button(L.t("session.reconnect")) { Sessions.shared.reconnect(state.id) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(returnKey)
                }
                Button(L.t("session.close")) { AppModel.shared.close(tab: state.id) }
            }
            .controlSize(.large)
        }
        .frame(maxWidth: 440, alignment: .leading)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DialogColors.page(AppModel.shared.tabColors), ignoresSafeAreaEdges: [])
    }
}

/// An RDP tab whose session dropped, while it brings it back: what it waits for or which attempt
/// this is. "Reconnect" connects as ever, its VPN brought up; "Cancel" ends the waiting.
struct ReturningCenter: View {
    let state: SessionState

    private var returnKey: KeyboardShortcut? { AppModel.shared.activeTabId == state.id ? .defaultAction : nil }

    private var text: String? {
        switch state.coming {
        case .wait(.vpn(let name)): return L.t("return.vpn", name.vpnShown)
        case .wait(.network): return L.t("return.network")
        case .attempt(let n): return L.t("return.attempt", n, RdpReturn.attempts)
        default: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(L.t("return.title")).font(.system(size: 17, weight: .semibold))
            }
            Text(text ?? " ").font(.system(size: 13)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(L.t("session.reconnect")) { Sessions.shared.reconnect(state.id) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(returnKey)
                Button(L.t("common.cancel")) { Sessions.shared.cancelReturn(state.id) }
            }
            .controlSize(.large)
        }
        .frame(maxWidth: 440, alignment: .leading)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DialogColors.page(AppModel.shared.tabColors), ignoresSafeAreaEdges: [])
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
