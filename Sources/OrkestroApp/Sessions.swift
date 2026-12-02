#if os(macOS)
import AppKit
import Observation
import OrkestroCore
import SwiftUI

enum SessionStatus: Equatable { case connecting, ready, closed, error }

/// What a connecting tab shows: the steps (VPN → server → login) and, on failure, the error.
@MainActor
@Observable
final class SessionState {
    let id: String
    var node: Node
    var status: SessionStatus = .connecting
    var serverStep = false
    var retrying = false
    var error: String?
    var details: String?
    /// Credentials typed once for this tab (not saved).
    var oneTimeUser: String?
    var oneTimePassword: String?
    var oneTimeDomain: String?
    /// SSH: folder to `cd` into once the shell is up ("Open in Terminal" from a file tab).
    var startDir: String?

    init(id: String, node: Node) {
        self.id = id
        self.node = node
    }
}

/// A one-time credential prompt for a session (username / password / domain not saved).
struct CredentialAsk: Identifiable {
    let id: String
    var name: String
    var kind: NodeKind
    var username: String
    var domain: String
    var needUser: Bool
    var continuation: CheckedContinuation<(user: String, password: String, domain: String)?, Never>
}

/// A server certificate or key to accept (new or changed).
struct TrustAsk: Identifiable {
    let id = UUID()
    var entry: TrustEntry
    var changed: Bool
    var previous: String?
    var continuation: CheckedContinuation<TrustAnswer, Never>
}

enum TrustAnswer { case reject, once, remember }

/// All open sessions, by tab id. Each kind (SSH, files, RDP) has its own connection object.
@MainActor
@Observable
final class Sessions {
    static let shared = Sessions()

    private(set) var states: [String: SessionState] = [:]
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    var ssh: [String: SshSession] = [:]
    var files: [String: FilesSession] = [:]
    var rdp: [String: RdpSession] = [:]

    func state(_ id: String) -> SessionState? { states[id] }

    func status(_ id: String) -> SessionStatus {
        if id == "home" { return .ready }
        return states[id]?.status ?? .closed
    }

    func start(tab: TabItem, node: Node, sftp: Bool = false, startDir: String? = nil) {
        let st = SessionState(id: tab.id, node: node)
        st.startDir = startDir
        states[tab.id] = st
        connect(st, sftp: sftp, firstTry: true)
    }

    func reconnect(_ id: String) {
        guard let st = states[id] else { return }
        disconnect(id)
        if let fresh = AppModel.shared.node(st.node.id) { st.node = fresh }
        st.status = .connecting
        st.error = nil
        st.details = nil
        st.serverStep = false
        st.retrying = false
        connect(st, sftp: files[id]?.isSftp ?? (st.node.kind == .ssh && AppModel.shared.tabs.first { $0.id == id }?.kind == .files), firstTry: true)
    }

    /// VPN first, then the connection itself (with one more try when the VPN was just brought up
    /// and the server didn't answer).
    private func connect(_ st: SessionState, sftp: Bool, firstTry: Bool) {
        tasks[st.id]?.cancel()
        tasks[st.id] = Task { @MainActor in
            let model = AppModel.shared
            var fresh = false
            if let vpn = Tree.vpn(for: st.node, in: model.nodes) {
                let r = await VpnController.shared.ensure(vpn, session: st.id, host: st.node.host)
                if Task.isCancelled { return }
                if let e = r.error {
                    fail(st, e)
                    return
                }
                fresh = r.fresh
            }
            guard let creds = await credentials(st) else {
                fail(st, L.t("vpn.canceled"))
                return
            }
            st.serverStep = true
            do {
                try await open(st, creds: creds, sftp: sftp, quickFail: fresh)
                st.status = .ready
                AppModel.shared.focusRequest += 1
            } catch let e as ConnectError where fresh && e.noAnswer {
                st.retrying = true
                VpnController.shared.retrying(st.id)
                do {
                    try await open(st, creds: creds, sftp: sftp, quickFail: false)
                    st.status = .ready
                } catch {
                    fail(st, describe(error))
                }
            } catch {
                if !Task.isCancelled { fail(st, describe(error)) }
            }
        }
    }

    private func open(_ st: SessionState, creds: Credentials, sftp: Bool, quickFail: Bool) async throws {
        switch st.node.kind {
        case .ssh where !sftp:
            let s = ssh[st.id] ?? SshSession(state: st)
            ssh[st.id] = s
            try await s.connect(creds, quickFail: quickFail)
        case .ssh, .ftp:
            let s = files[st.id] ?? FilesSession(state: st, sftp: sftp || st.node.encryption == .sftp)
            files[st.id] = s
            try await s.connect(creds, quickFail: quickFail)
        case .rdp:
            let s = rdp[st.id] ?? RdpSession(state: st)
            rdp[st.id] = s
            try await s.connect(creds, quickFail: quickFail)
        case .folder:
            break
        }
    }

    private func fail(_ st: SessionState, _ text: String) {
        st.status = .error
        st.error = text
        Log.shared.warn("session \(st.id.prefix(8)) \(st.node.host): \(text)")
    }

    func describe(_ error: Error) -> String {
        if let e = error as? ConnectError { return e.message }
        return error.localizedDescription
    }

    /// Saved username/password, or asked once for this tab when missing.
    private func credentials(_ st: SessionState) async -> Credentials? {
        let n = st.node
        let model = AppModel.shared
        var user = st.oneTimeUser ?? n.username
        var domain = st.oneTimeDomain ?? n.domain
        var password = st.oneTimePassword ?? n.password.flatMap { try? model.store.decrypt($0) }
        let anonymousFtp = n.kind == .ftp && n.encryption != .sftp && n.username.isEmpty
        let needUser = user.isEmpty && !anonymousFtp
        if (needUser || password == nil) && !anonymousFtp {
            let answer: (user: String, password: String, domain: String)? = await withCheckedContinuation { cont in
                model.credentialAsk = CredentialAsk(
                    id: st.id, name: n.name, kind: n.kind, username: user, domain: domain, needUser: needUser,
                    continuation: cont)
            }
            guard let answer else { return nil }
            user = answer.user
            password = answer.password
            domain = answer.domain
            st.oneTimeUser = user
            st.oneTimePassword = password
            st.oneTimeDomain = domain
        }
        return Credentials(user: user, password: password ?? "", domain: domain)
    }

    func disconnect(_ id: String) {
        tasks[id]?.cancel()
        tasks[id] = nil
        ssh[id]?.close()
        files[id]?.close()
        rdp[id]?.close()
    }

    func close(_ id: String) {
        disconnect(id)
        ssh[id] = nil
        files[id] = nil
        rdp[id] = nil
        states[id] = nil
    }

    func closeAll() { for id in Array(states.keys) { close(id) } }

    /// A VPN went down (or was disconnected): the open sessions that go through it can't work any
    /// more, so they end now and say why — over a gone VPN, a connection can take minutes to notice
    /// by itself (RDP waits for TCP to time out).
    func vpnDropped(_ name: String) {
        let nodes = AppModel.shared.nodes
        for st in states.values where st.status == .ready && Tree.vpn(for: st.node, in: nodes) == name {
            disconnect(st.id)
            st.status = .error
            st.error = L.t("session.vpnDropped", name.vpnShown)
            st.details = nil
            Log.shared.warn("session \(st.id.prefix(8)) \(st.node.host): VPN \(name) went down")
            VpnController.shared.sessionEnded(st.id)
        }
    }

    /// The session ended by itself (server closed it, network dropped). A drop is told in plain
    /// words — and when the connection's VPN is no longer up, that it was the VPN; the library's
    /// own text goes under it. The VPN is asked before the session lets go of it (which may stop it).
    func ended(_ id: String, error: String?) {
        // Already ended and told why (e.g. its VPN went down): the late report changes nothing.
        guard let st = states[id], st.status != .error, st.status != .closed else { return }
        guard let error else {
            st.status = .closed
            VpnController.shared.sessionEnded(id)
            return
        }
        st.status = .error
        st.error = L.t("session.dropped")
        st.details = error
        guard let vpn = Tree.vpn(for: st.node, in: AppModel.shared.nodes) else {
            VpnController.shared.sessionEnded(id)
            return
        }
        Task {
            if await !VpnController.shared.isUp(vpn), st.status == .error { st.error = L.t("session.vpnDropped", vpn.vpnShown) }
            VpnController.shared.sessionEnded(id)
        }
    }

    func sendCtrlAltDel() {
        let model = AppModel.shared
        guard let s = rdp[model.activeTabId], states[model.activeTabId]?.status == .ready else {
            model.toast(L.t("tools.notRdp"))
            return
        }
        s.sendCtrlAltDel()
        model.toast(L.t("tools.cadSent"))
    }

    func showInfo(_ id: String) { rdp[id]?.showInfo = true }

    /// Server identity check (TLS certificate or SSH key): remembered → ok; else ask the user.
    func checkTrust(_ entry: TrustEntry, enabled: Bool) async -> Bool {
        guard enabled else { return true }
        let model = AppModel.shared
        let known = model.store.trust().filter { $0.kind == entry.kind && $0.host == entry.host && $0.port == entry.port }
        if known.contains(where: { $0.fingerprint == entry.fingerprint }) { return true }
        if acceptedOnce.contains(entry.fingerprint + entry.host) { return true }
        let answer: TrustAnswer = await withCheckedContinuation { cont in
            model.trustAsk = TrustAsk(entry: entry, changed: !known.isEmpty, previous: known.first?.fingerprint, continuation: cont)
        }
        switch answer {
        case .reject:
            return false
        case .once:
            acceptedOnce.insert(entry.fingerprint + entry.host)
            return true
        case .remember:
            var all = model.store.trust().filter { !($0.kind == entry.kind && $0.host == entry.host && $0.port == entry.port) }
            all.append(entry)
            try? model.store.save(trust: all)
            return true
        }
    }

    @ObservationIgnored private var acceptedOnce = Set<String>()
}

struct Credentials {
    var user: String
    var password: String
    var domain: String
}

/// Connection failure with a text for the tab.
struct ConnectError: Error {
    var message: String
    /// The server never answered (timeout, no route): worth one more try after a fresh VPN.
    var noAnswer = false
}
#endif
