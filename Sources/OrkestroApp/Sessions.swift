#if os(macOS)
import AppKit
import Observation
import OrkestroCore
import SwiftUI

enum SessionStatus: Equatable {
    case connecting, ready, closed, error
    /// An RDP session that dropped, while its tab brings it back (RdpReturn).
    case returning

    /// Working, or on the way there for the first time. A tab that has lost its session looks like
    /// an ended one until it has it again (grey, as in Orkestro W).
    var live: Bool { self == .connecting || self == .ready }
}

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
    /// "Connect As…": the saved user name and password are not used; the tab asks for them
    /// (once — "Reconnect" goes with what was typed).
    var asAnother = false
    /// SSH: the terminal's background, for the margin around it.
    var terminalBackground: NSColor = .textBackgroundColor
    /// RDP: what the tab is doing to bring its dropped session back.
    var coming: RdpReturn.Next?
    @ObservationIgnored var plan = RdpReturn()
    /// Every attempt failed, and when (see Sessions.vpnCameUp).
    @ObservationIgnored var gaveUp: TimeInterval?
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
    /// The tab that asks (its question goes away with it).
    var session: String?
    var entry: TrustEntry
    var changed: Bool
    var previous: String?
    /// Why a certificate is not trusted by itself (shown for a new one).
    var why = TrustReason()
    var continuation: CheckedContinuation<TrustAnswer, Never>
}

/// What is known about a certificate macOS doesn't trust: the server issued it to itself, its
/// name doesn't match the address, it is an RDP server's (Windows makes such certificates).
struct TrustReason {
    var selfIssued = false
    var mismatch = false
    var rdp = false

    /// From the server's certificate (DER) and the address the connection goes to.
    init(der: Data? = nil, host: String = "", rdp: Bool = false) {
        self.rdp = rdp
        guard let der, let info = X509Info(der: der) else { return }
        selfIssued = info.selfIssued
        mismatch = !info.matches(host: host)
    }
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

    /// `asAnother`: "Connect As…". `like`: a tab whose typed user this one goes with (SFTP or a
    /// terminal opened from a tab that was connected as another user).
    func start(tab: TabItem, node: Node, sftp: Bool = false, startDir: String? = nil, asAnother: Bool = false, like: String? = nil) {
        let st = SessionState(id: tab.id, node: node)
        st.startDir = startDir
        st.asAnother = asAnother
        if let o = like.flatMap({ states[$0] }), o.asAnother {
            st.asAnother = true
            st.oneTimeUser = o.oneTimeUser
            st.oneTimePassword = o.oneTimePassword
            st.oneTimeDomain = o.oneTimeDomain
        }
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
        st.coming = nil
        st.gaveUp = nil
        st.plan = RdpReturn()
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
            // The username or password has to be asked for: first see that the address answers.
            // A server that is not there fails here, with the error a connection would give,
            // before anything is typed. (With both saved there is no extra check: the
            // connection itself tells.)
            if needsCredentials(st) {
                st.serverStep = true
                do {
                    try await reachable(st.node, quick: fresh)
                } catch let e as ConnectError where fresh && e.noAnswer {
                    // The VPN has just come up: one more try, as for the connection itself.
                    st.retrying = true
                    VpnController.shared.retrying(st.id)
                    do {
                        try await reachable(st.node, quick: false)
                    } catch {
                        if !Task.isCancelled { fail(st, describe(error), details: (error as? ConnectError)?.details) }
                        return
                    }
                } catch {
                    if !Task.isCancelled { fail(st, describe(error), details: (error as? ConnectError)?.details) }
                    return
                }
                if Task.isCancelled { return }
            }
            guard let creds = await credentials(st) else {
                // Cancelled by the user — or the tab was closed / reconnects (then nothing to say).
                if !Task.isCancelled { fail(st, L.t("vpn.canceled")) }
                return
            }
            if Task.isCancelled { return }
            st.serverStep = true
            do {
                try await open(st, creds: creds, sftp: sftp, quickFail: fresh)
                // Gone again in the same moment: `ended` has seen to it.
                guard !Task.isCancelled, st.status == .connecting else { return }
                st.status = .ready
                AppModel.shared.focusRequest += 1
            } catch let e as ConnectError where fresh && e.noAnswer {
                st.retrying = true
                VpnController.shared.retrying(st.id)
                do {
                    try await open(st, creds: creds, sftp: sftp, quickFail: false)
                    guard !Task.isCancelled, st.status == .connecting else { return }
                    st.status = .ready
                } catch {
                    if !Task.isCancelled { fail(st, describe(error), details: (error as? ConnectError)?.details) }
                }
            } catch {
                if !Task.isCancelled { fail(st, describe(error), details: (error as? ConnectError)?.details) }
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

    /// `details`: the library's own words under the plain text (as after a dropped session).
    private func fail(_ st: SessionState, _ text: String, details: String? = nil) {
        st.status = .error
        st.error = text
        st.details = details
        Log.shared.warn("session \(st.id.prefix(8)) \(st.node.host): \(details ?? text)")
    }

    func describe(_ error: Error) -> String {
        if let e = error as? ConnectError { return e.message }
        return error.localizedDescription
    }

    /// Will `credentials` have to ask (no saved username or password, none typed for this tab)?
    private func needsCredentials(_ st: SessionState) -> Bool {
        let n = st.node
        if st.asAnother { return st.oneTimeUser == nil }
        if n.kind == .ftp && n.encryption != .sftp && n.username.isEmpty { return false }
        let user = st.oneTimeUser ?? n.username
        let password = st.oneTimePassword ?? n.password.flatMap { try? AppModel.shared.store.decrypt($0) }
        return user.isEmpty || password == nil
    }

    /// Does the server's address and port answer? Off the main thread; the errors are those of
    /// a connection.
    private func reachable(_ n: Node, quick: Bool) async throws {
        let host = n.host
        let port = n.port
        let timeout: TimeInterval = quick ? 8 : 15
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try checkReachable(host: host, port: port, timeout: timeout)
                    cont.resume()
                } catch let e as SshError {
                    cont.resume(throwing: ConnectError(message: e.message, noAnswer: e.noAnswer))
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    /// Saved username/password, or asked once for this tab when missing.
    private func credentials(_ st: SessionState) async -> Credentials? {
        let n = st.node
        let model = AppModel.shared
        if st.asAnother {
            // Nothing saved is used. The window is empty, but for a domain the connection
            // keeps in its own field.
            if st.oneTimeUser == nil {
                let answer: (user: String, password: String, domain: String)? = await withCheckedContinuation { cont in
                    model.ask(CredentialAsk(
                        id: st.id, name: n.name, kind: n.kind, username: "", domain: n.kind == .rdp ? n.domain : "", needUser: true,
                        continuation: cont))
                }
                guard let answer else { return nil }
                st.oneTimeUser = answer.user
                st.oneTimePassword = answer.password
                st.oneTimeDomain = answer.domain
                model.showUser(answer.user, onTab: st.id)
            }
            return Credentials(user: st.oneTimeUser ?? "", password: st.oneTimePassword ?? "", domain: st.oneTimeDomain ?? "")
        }
        var user = st.oneTimeUser ?? n.username
        var domain = st.oneTimeDomain ?? n.domain
        var password = st.oneTimePassword ?? n.password.flatMap { try? model.store.decrypt($0) }
        let anonymousFtp = n.kind == .ftp && n.encryption != .sftp && n.username.isEmpty
        let needUser = user.isEmpty && !anonymousFtp
        if (needUser || password == nil) && !anonymousFtp {
            let answer: (user: String, password: String, domain: String)? = await withCheckedContinuation { cont in
                model.ask(CredentialAsk(
                    id: st.id, name: n.name, kind: n.kind, username: user, domain: domain, needUser: needUser,
                    continuation: cont))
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

    /// The tab's connection failed on its login (a wrong password, as the error says).
    func wrongPassword(_ id: String) -> Bool {
        guard let st = states[id], st.status == .error || st.status == .closed else { return false }
        return ErrorExplain.key(st.details ?? st.error) == .auth
    }

    /// After a wrong password: the login window again — the user name filled in, the password
    /// empty — and a new connection with what was typed. It stays with this tab only; nothing is
    /// saved (0.90, as Orkestro W).
    func enterPassword(_ id: String) {
        guard let st = states[id] else { return }
        let n = st.node
        let user = st.oneTimeUser ?? n.username
        let domain = st.oneTimeDomain ?? n.domain
        Task { @MainActor in
            let answer: (user: String, password: String, domain: String)? = await withCheckedContinuation { cont in
                AppModel.shared.ask(CredentialAsk(
                    id: st.id, name: n.name, kind: n.kind, username: user, domain: n.kind == .rdp ? domain : "",
                    needUser: user.isEmpty, continuation: cont))
            }
            guard let answer, states[id] === st else { return }
            st.oneTimeUser = answer.user
            st.oneTimePassword = answer.password
            st.oneTimeDomain = answer.domain
            reconnect(id)
        }
    }

    func disconnect(_ id: String) {
        tasks[id]?.cancel()
        tasks[id] = nil
        // A question this tab was waiting on (password, server identity) goes with it.
        AppModel.shared.dropAsks(session: id)
        let start = Date()
        ssh[id]?.close()
        files[id]?.close()
        rdp[id]?.close()
        // Closing must not hold the window: if it ever does, the log says where.
        let took = Date().timeIntervalSince(start)
        if took > 0.5 { Log.shared.warn("session \(id.prefix(8)): closing took \(String(format: "%.1f", took)) s") }
    }

    func close(_ id: String) {
        files[id]?.finish()
        disconnect(id)
        ssh[id] = nil
        files[id] = nil
        rdp[id] = nil
        states[id] = nil
    }

    func closeAll() { for id in Array(states.keys) { close(id) } }

    /// A VPN went down (or was disconnected): the open sessions that go through it can't work any
    /// more, so they end now and say why — over a gone VPN, a connection can take minutes to notice
    /// by itself (RDP waits for TCP to time out). An RDP tab then waits for the VPN.
    func vpnDropped(_ name: String) {
        let nodes = AppModel.shared.nodes
        for st in Array(states.values) where st.status == .ready && Tree.vpn(for: st.node, in: nodes) == name {
            disconnect(st.id)
            Log.shared.warn("session \(st.id.prefix(8)) \(st.node.host): VPN \(name) went down")
            let why = L.t("session.vpnDropped", name.vpnShown)
            if st.node.kind == .rdp {
                comeBack(st, why: why, details: nil)
                continue
            }
            st.status = .error
            st.error = why
            st.details = nil
            VpnController.shared.sessionEnded(st.id)
        }
    }

    /// A VPN came up, whoever connected it. The tabs that wait for it see that themselves. But a
    /// VPN whose way is broken stays "connected" for macOS for minutes, and all attempts of a tab
    /// can fail meanwhile: when such a VPN comes up anew soon after, they start again.
    func vpnCameUp(_ name: String) {
        let nodes = AppModel.shared.nodes
        for st in Array(states.values) where st.status == .error && Tree.vpn(for: st.node, in: nodes) == name {
            guard let at = st.gaveUp, Self.uptime - at < RdpReturn.patience else { continue }
            comeBack(st, why: st.error, details: st.details)
        }
    }

    // MARK: a dropped RDP session comes back (RdpReturn)

    /// Stands still while the Mac sleeps.
    private static var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// `why`: what the tab says should it not come back.
    private func comeBack(_ st: SessionState, why: String?, details: String?) {
        tasks[st.id]?.cancel()
        // Brought back and gone in the same moment, before the attempt could say so.
        if st.status == .returning { st.plan.connected(now: Self.uptime) }
        st.status = .returning
        st.error = why
        st.details = details
        st.coming = nil
        st.gaveUp = nil
        st.retrying = false
        st.plan.dropped(now: Self.uptime)
        tasks[st.id] = Task { @MainActor in await bringBack(st) }
    }

    private func bringBack(_ st: SessionState) async {
        let name = "session \(st.id.prefix(8)) \(st.node.host)"
        var waited = false
        var lastError: String?
        while !Task.isCancelled {
            if let fresh = AppModel.shared.node(st.node.id) { st.node = fresh }
            let need = await missing(st)
            if Task.isCancelled { return }
            switch st.plan.next(need: need, now: Self.uptime) {
            case .wait(let need):
                if st.coming != .wait(need) {
                    st.coming = .wait(need)
                    if case .vpn(let vpn) = need {
                        st.error = L.t("session.vpnDropped", vpn.vpnShown)
                        st.details = nil
                        Log.shared.info("\(name): waits for VPN \(vpn)")
                    } else {
                        Log.shared.info("\(name): waits for a network")
                    }
                    await VpnController.shared.leave(st.id)
                }
                waited = true
                try? await Task.sleep(for: .seconds(1))
            case .pause(let seconds):
                try? await Task.sleep(for: .seconds(seconds))
            case .attempt(let n):
                st.coming = .attempt(n)
                Log.shared.info("\(name): attempt \(n) of \(RdpReturn.attempts) to bring the session back")
                guard let failed = await attempt(st, afterWait: waited) else { return }
                Log.shared.info("\(name): attempt \(n) failed: \(failed)")
                lastError = failed
                waited = false
            case .giveUp(let need):
                Log.shared.warn("\(name): not brought back (\(need == nil ? "every attempt failed" : "waited long enough"))")
                if need == nil {
                    stopReturning(st, error: L.t("return.failed"), details: lastError)
                    st.gaveUp = Self.uptime
                } else {
                    stopReturning(st, error: st.error, details: st.details)
                }
                return
            }
        }
    }

    /// What the tab needs and has not got. Its VPN, when it is up, is the tab's again from here on.
    private func missing(_ st: SessionState) async -> RdpReturn.Need? {
        let vpns = VpnController.shared
        guard vpns.online else { return .network }
        guard let vpn = Tree.vpn(for: st.node, in: AppModel.shared.nodes) else { return nil }
        guard vpns.connected.contains(vpn), await vpns.join(vpn, session: st.id) else { return .vpn(vpn) }
        return nil
    }

    /// One attempt. Returns why it failed; nil when nothing more is to be done — it succeeded, it
    /// must not be repeated, or the tab was closed.
    private func attempt(_ st: SessionState, afterWait: Bool) async -> String? {
        // Nothing saved any more and nothing typed in this tab: a window that asks doesn't open by
        // itself, "Reconnect" opens it.
        guard !needsCredentials(st), let creds = await credentials(st) else {
            if !Task.isCancelled { stopReturning(st, error: st.error, details: st.details) }
            return nil
        }
        if Task.isCancelled { return nil }
        do {
            try await open(st, creds: creds, sftp: false, quickFail: afterWait)
            guard !Task.isCancelled, st.status == .returning else { return nil }
            st.plan.connected(now: Self.uptime)
            st.error = nil
            st.details = nil
            st.retrying = false
            st.status = .ready
            Log.shared.info("session \(st.id.prefix(8)) \(st.node.host): brought back")
            // The keyboard: only to the tab on screen, and not out of a field being typed in.
            if AppModel.shared.activeTabId == st.id, !(NSApp.keyWindow?.firstResponder is NSText) {
                AppModel.shared.focusRequest += 1
            }
            return nil
        } catch {
            if Task.isCancelled { return nil }
            let e = error as? ConnectError
            if e?.declined == true || RdpReturn.isRefusal(e?.details ?? e?.message) {
                stopReturning(st, error: describe(error), details: e?.details)
                Log.shared.warn("session \(st.id.prefix(8)) \(st.node.host): refused, no more attempts: \(e?.details ?? describe(error))")
                return nil
            }
            return describe(error)
        }
    }

    /// The tab is an ended one now, with Reconnect.
    private func stopReturning(_ st: SessionState, error: String?, details: String?) {
        st.status = .error
        st.error = error
        st.details = details
        st.coming = nil
        VpnController.shared.sessionEnded(st.id)
    }

    /// "Cancel" on the tab: no more attempts, no more waiting. It says why the session dropped.
    func cancelReturn(_ id: String) {
        guard let st = states[id], st.status == .returning else { return }
        disconnect(id)
        Log.shared.info("session \(id.prefix(8)) \(st.node.host): bringing back cancelled")
        stopReturning(st, error: st.error, details: st.details)
    }

    /// The session ended by itself (server closed it, network dropped). A drop is told in plain
    /// words — and when the connection's VPN is no longer up, that it was the VPN; the library's
    /// own text goes under it. The VPN is asked before the session lets go of it (which may stop it).
    /// `explain`: the error is a library's raw text (FreeRDP's) — say it in plain words when it
    /// is a known one ("The session was taken over by another connection").
    func ended(_ id: String, error: String?, explain: Bool = false) {
        // Already ended and told why (e.g. its VPN went down): the late report changes nothing.
        guard let st = states[id], st.status != .error, st.status != .closed else { return }
        files[id]?.connectionLost()
        guard let error else {
            st.status = .closed
            VpnController.shared.sessionEnded(id)
            return
        }
        if st.node.kind == .rdp, explain, RdpReturn.isDrop(error) {
            comeBack(st, why: ErrorExplain.text(error) ?? L.t("session.dropped"), details: error)
            return
        }
        st.status = .error
        st.error = (explain ? ErrorExplain.text(error) : nil) ?? L.t("session.dropped")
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

    /// The server closed a working RDP session and said why: the tab is ended, with that line
    /// under "Session ended" (none when the user logged off themselves). Not an error: nothing
    /// broke. A tab already ended for a reason of ours (its VPN went down) keeps that reason.
    func endedByServer(_ id: String, reason: String?) {
        guard let st = states[id], st.status != .error, st.status != .closed else { return }
        st.status = .closed
        st.error = reason
        st.details = nil
        VpnController.shared.sessionEnded(id)
    }

    func sendCtrlAltDel() { sendCtrlAltDel(tab: AppModel.shared.activeTabId) }

    /// To one tab (its right-click menu), whichever tab is in front.
    func sendCtrlAltDel(tab id: String) {
        let model = AppModel.shared
        guard let s = rdp[id], states[id]?.status == .ready else {
            model.toast(L.t("tools.notRdp"))
            return
        }
        s.sendCtrlAltDel()
        model.toast(L.t("tools.cadSent"))
    }

    func showInfo(_ id: String) { rdp[id]?.showInfo = true }

    /// Server identity check (TLS certificate or SSH key): remembered → ok; else ask the user.
    /// `session`: the tab that asks; `why`: what is known about an untrusted certificate.
    func checkTrust(_ entry: TrustEntry, enabled: Bool, session: String? = nil, why: TrustReason = TrustReason()) async -> Bool {
        guard enabled else { return true }
        let model = AppModel.shared
        let known = model.store.trust().filter { $0.kind == entry.kind && $0.host == entry.host && $0.port == entry.port }
        if known.contains(where: { $0.fingerprint == entry.fingerprint }) { return true }
        if acceptedOnce.contains(entry.fingerprint + entry.host) { return true }
        let answer: TrustAnswer = await withCheckedContinuation { cont in
            model.ask(TrustAsk(session: session, entry: entry, changed: !known.isEmpty, previous: known.first?.fingerprint,
                               why: why, continuation: cont))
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
            // Connected either way; if the choice could not be written, the user is told that the
            // question will come again.
            do {
                try model.store.save(trust: all)
            } catch {
                acceptedOnce.insert(entry.fingerprint + entry.host)
                model.toast(L.t("trust.notSaved", model.message(error)), tone: .error, sticky: true)
            }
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
    /// The library's own text, when `message` says it in plain words.
    var details: String?
    /// The user did not accept the server's certificate.
    var declined = false
}
#endif
