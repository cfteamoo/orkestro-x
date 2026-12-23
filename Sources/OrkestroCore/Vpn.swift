import Foundation

// VPN control, the same behaviour as Orkestro (src/main/vpn.ts):
// - the service list comes from `scutil --nc list`, full names from `networksetup
//   -listallnetworkservices` (scutil truncates long names); modems are hidden;
// - L2TP starts with `networksetup -connectpppoeservice` (no "missing shared secret" window),
//   other types with `scutil --nc start <id>`;
// - after "connected" the route to the server may not exist yet: wait until it changes (≤ 5 s).

public enum VpnState: String, Sendable { case connected, connecting, disconnected, disconnecting, invalid, unknown }

public struct VpnService: Equatable, Sendable {
    public var id: String
    public var name: String
    public var type: String
    public var state: VpnState

    public init(id: String, name: String, type: String, state: VpnState) {
        self.id = id
        self.name = name
        self.type = type
        self.state = state
    }

    public var isL2tp: Bool { type.lowercased().contains("l2tp") }
}

public enum VpnParse {
    static func state(_ s: String) -> VpnState { VpnState(rawValue: s.trimmingCharacters(in: .whitespaces).lowercased()) ?? .unknown }

    /// The closing quote is optional: scutil cuts a long name to its column width and the quote
    /// goes with it (`"Gateway … (AB-17 [PPP:L2TP]`). Orkestro's pattern needed both quotes and
    /// skipped such services.
    static let ncLine = try! NSRegularExpression(pattern: #"\(([^)]+)\)\s+([0-9A-F-]{36})\s+.*?"(.*?)(")?\s+\[([^\]]+)\]\s*$"#, options: [.caseInsensitive])

    /// `scutil --nc list` lines: `* (Disconnected)   UUID PPP --> L2TP   "Office VPN"   [PPP:L2TP]`.
    /// A name cut by scutil (no closing quote) ends with "…", so `fullName` looks it up by prefix.
    public static func ncList(_ out: String) -> [(id: String, shortName: String, type: String, state: VpnState)] {
        var res: [(String, String, String, VpnState)] = []
        for line in out.split(separator: "\n", omittingEmptySubsequences: true).map(String.init) {
            let r = NSRange(line.startIndex..., in: line)
            guard let m = ncLine.firstMatch(in: line, range: r), m.numberOfRanges == 6 else { continue }
            func g(_ i: Int) -> String { Range(m.range(at: i), in: line).map { String(line[$0]) } ?? "" }
            let type = g(5)
            if type.range(of: "modem|serial", options: [.regularExpression, .caseInsensitive]) != nil { continue }
            var name = g(3)
            if m.range(at: 4).location == NSNotFound {
                while name.last?.isWhitespace == true { name.removeLast() }
                name += "…"
            }
            res.append((g(2), name, type, state(g(1))))
        }
        return res
    }

    /// `networksetup -listallnetworkservices`: the first line is a legend; `*` marks disabled ones.
    public static func services(_ out: String) -> [String] {
        out.split(separator: "\n", omittingEmptySubsequences: false).dropFirst().map { line -> String in
            var l = String(line)
            if l.hasPrefix("*") { l = String(l.dropFirst()).trimmingCharacters(in: .whitespaces) }
            while l.last?.isWhitespace == true { l.removeLast() }
            return l
        }.filter { !$0.isEmpty }
    }

    /// Full service name for a (possibly truncated) scutil name.
    public static func fullName(_ short: String, _ services: [String]) -> String {
        if services.contains(short) { return short }
        var base = short
        if base.hasSuffix("...") { base.removeLast(3) } else if base.hasSuffix("…") { base.removeLast() }
        let matches = services.filter { $0.hasPrefix(base) }
        return matches.count == 1 ? matches[0] : short
    }

    /// VPN services sorted A–Z (numbers as numbers).
    public static func merge(nc: String, services servicesOut: String) -> [VpnService] {
        let services = self.services(servicesOut)
        return ncList(nc).map { VpnService(id: $0.id, name: fullName($0.shortName, services), type: $0.type, state: $0.state) }
            .sorted { Tree.compareNames($0.name, $1.name) }
    }

    /// First line of `scutil --nc status <id>`.
    public static func status(_ out: String) -> VpnState { state(String(out.split(separator: "\n").first ?? "")) }

    /// The interface in `route -n get <host>` output ("interface: ppp0").
    public static func routeInterface(_ out: String) -> String? {
        for line in out.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("interface:") {
                let v = t.dropFirst("interface:".count).trimmingCharacters(in: .whitespaces)
                return v.isEmpty ? nil : v
            }
        }
        return nil
    }
}

/// What the engine does to the system (real commands in the app, fakes in tests).
public protocol VpnOps: Sendable {
    func list() async throws -> [VpnService]
    func status(_ v: VpnService) async -> VpnState
    func start(_ v: VpnService) async throws
    func stop(_ v: VpnService) async
    func routeInterface(_ host: String) async -> String?
    /// Ask before taking `other` down for `name`; sessions = how many still use it.
    func confirmSwitch(name: String, other: String, sessions: Int) async -> Bool
    func log(_ line: String)
    /// Does the Mac have a network at all (a default route)? Without one a VPN is not dialled.
    func online() async -> Bool
}

public extension VpnOps {
    func online() async -> Bool { true }
}

public struct VpnSettings: Sendable {
    public var disconnectAfterLast = true
    public var disconnectOnQuit = true
    public var switchOthers = true
    public var askSwitch = true
    public init() {}
}

public struct VpnReady: Equatable, Sendable {
    public var error: String?
    /// The VPN was just brought up: the first connection may get one more try.
    public var fresh: Bool
}

/// Progress shown in a connecting tab.
public struct VpnStep: Equatable, Sendable {
    public var name: String
    public var done: Bool
    public var retry = false
    public init(name: String, done: Bool, retry: Bool = false) {
        self.name = name
        self.done = done
        self.retry = retry
    }
}

/// VPNs Orkestro looks after, sessions using them, switching between companies.
/// Calls of ensure() run one after another (several servers of one company share the VPN).
public actor VpnEngine {
    struct Owned { var service: VpnService; var sessions: Set<String> }

    public let ops: VpnOps
    var owned: [String: Owned] = [:]
    var pending = Set<String>()
    var cancelled = Set<String>()
    var busy = false
    var waiters: [CheckedContinuation<Void, Never>] = []
    /// A VPN that did not come up: when, and the error. Requests for it that were already
    /// waiting in the line then get that answer instead of dialling again one after another.
    var failed: [String: (at: Date, error: String)] = [:]
    /// Tabs that ask right now whether their VPN is up (join).
    var joining = Set<String>()

    public var connectTimeout: TimeInterval = 30
    public var statusPoll: TimeInterval = 0.5
    public var routeWait: TimeInterval = 5
    public var routePoll: TimeInterval = 0.2

    public var onStep: (@Sendable (String, VpnStep?) -> Void)?

    public init(ops: VpnOps) { self.ops = ops }

    public func setTiming(connect: TimeInterval, statusPoll: TimeInterval, routeWait: TimeInterval, routePoll: TimeInterval) {
        connectTimeout = connect
        self.statusPoll = statusPoll
        self.routeWait = routeWait
        self.routePoll = routePoll
    }

    public func setOnStep(_ f: @escaping @Sendable (String, VpnStep?) -> Void) { onStep = f }

    public var ownedNames: [String] { owned.keys.sorted() }

    private func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func releaseLock() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    /// Make sure the VPN is up before a session to `host` connects.
    ///
    /// Requests run one after another. What a request finds when its turn comes:
    /// - its session was cancelled meanwhile (the tab was closed, "Reconnect" pressed): it does
    ///   nothing — it used to dial for the whole timeout all the same;
    /// - the VPN failed to come up while it was waiting: it gets that error — several tabs of one
    ///   VPN used to dial it one after another, each for the whole timeout;
    /// - otherwise it dials, and stops at once when its session is cancelled.
    ///
    /// `own: false` (bringUp): the VPN comes up and is nobody's — no session is noted for it.
    public func ensure(_ name: String, session: String, host: String, settings: VpnSettings, company: Set<String>,
                       own: Bool = true) async -> VpnReady {
        let asked = Date()
        pending.insert(session)
        await acquire()
        let r: VpnReady
        if cancelled.contains(session) {
            r = VpnReady(error: L.t("vpn.canceled"), fresh: false)
        } else if let f = failed[name], f.at >= asked {
            r = VpnReady(error: f.error, fresh: false)
        } else {
            r = await ensureNow(name, session: session, host: host, settings: settings, company: company, own: own)
        }
        releaseLock()
        pending.remove(session)
        if cancelled.remove(session) != nil {
            await release(session, settings: settings)
            return VpnReady(error: L.t("vpn.canceled"), fresh: false)
        }
        return r
    }

    /// A tab that comes back by itself after a drop: is its VPN up? Then the tab goes through it
    /// and holds it, as after `ensure`. Nothing is dialled, and no other VPN is taken down for it.
    public func join(_ name: String, session: String) async -> Bool {
        joining.insert(session)
        let up = (try? await ops.list())?.first { $0.name == name && $0.state == .connected }
        // Taken out meanwhile: the tab was closed (release), it must not hold anything now.
        guard joining.remove(session) != nil, let up else { return false }
        if owned[name]?.sessions.contains(session) != true {
            ops.log("vpn \"\(name)\" is up: session \(session.prefix(8)) goes through it again")
        }
        own(up, session)
        return true
    }

    /// The tab's VPN is gone and the tab waits for it: it holds it no longer. Nothing is stopped
    /// (as `release` would): the VPN is down, or macOS is bringing it back.
    public func leave(_ session: String) {
        joining.remove(session)
        onStep?(session, nil)
        for name in Array(owned.keys) { owned[name]?.sessions.remove(session) }
    }

    private func own(_ s: VpnService, _ session: String) {
        if owned[s.name] != nil { owned[s.name]!.sessions.insert(session) } else { owned[s.name] = Owned(service: s, sessions: [session]) }
    }

    /// Bring a VPN up for something outside the app's tabs (another RDP program, "Connect
    /// With"). Nothing is noted for it, so the engine does not take it down by itself — unless
    /// a tab uses it later: then it is that tab's, and goes down after the last such tab.
    public func bringUp(_ name: String, host: String, settings: VpnSettings, company: Set<String>) async -> VpnReady {
        await ensure(name, session: "outside-\(UUID().uuidString)", host: host, settings: settings, company: company, own: false)
    }

    private func ensureNow(_ name: String, session: String, host: String, settings: VpnSettings, company: Set<String>,
                           own: Bool) async -> VpnReady {
        // Progress goes to the tab; a request from outside the tabs has none.
        func step(_ done: Bool) { if own { onStep?(session, VpnStep(name: name, done: done)) } }
        let list: [VpnService]
        do { list = try await ops.list() } catch { return VpnReady(error: L.t("vpn.failed", name.vpnShown, "\(error)"), fresh: false) }
        guard let svc = list.first(where: { $0.name == name }) else {
            ops.log("vpn \"\(name)\" not found (session \(session.prefix(8)))")
            return VpnReady(error: L.t("vpn.notFound", name.vpnShown), fresh: false)
        }
        step(false)
        if !(await switchTo(name, list: list, settings: settings, company: company)) {
            return VpnReady(error: L.t("vpn.switchCanceled"), fresh: false)
        }
        let state = await ops.status(svc)
        if state == .connected {
            ops.log("vpn \"\(name)\" already connected\(owned[name] == nil && own ? " (taken over)" : ""), session \(session.prefix(8))")
            if own { self.own(svc, session) }
            step(true)
            return VpnReady(error: nil, fresh: false)
        }
        // No network: nothing to dial through. Said at once, the VPN is left alone.
        if !(await ops.online()) {
            ops.log("vpn \"\(name)\" not started: no network (session \(session.prefix(8)))")
            return fail(name, L.t("vpn.offline", name.vpnShown))
        }
        let before = await ops.routeInterface(host)
        let startNow = state != .connecting
        do {
            if startNow {
                if state == .disconnecting { _ = await waitFor(svc, timeout: 10) { $0 != .disconnecting } }
                ops.log("vpn \"\(name)\" start (was \(state.rawValue)) for session \(session.prefix(8))")
                try await ops.start(svc)
            }
        } catch {
            return VpnReady(error: L.t("vpn.failed", name.vpnShown, "\(error)"), fresh: false)
        }
        switch await waitConnected(svc, session: session) {
        case .connected:
            break
        case .cancelled:
            // The tab was closed or reconnects: the dialling stops now.
            ops.log("vpn \"\(name)\" start cancelled (session \(session.prefix(8)))")
            if startNow { await ops.stop(svc) }
            return VpnReady(error: L.t("vpn.canceled"), fresh: false)
        case .gaveUp:
            // macOS itself stopped dialling (no answer from the VPN server).
            ops.log("vpn \"\(name)\" did not connect (session \(session.prefix(8)))")
            return fail(name, L.t("vpn.didNotConnect", name.vpnShown))
        case .timeout:
            if startNow { await ops.stop(svc) }
            return fail(name, L.t("vpn.timeout", name.vpnShown, Int(connectTimeout)))
        }
        failed[name] = nil
        await waitRoute(name, host: host, before: before)
        if own { self.own(svc, session) }
        step(true)
        return VpnReady(error: nil, fresh: true)
    }

    /// Other companies' VPNs go down before this one comes up (asking when they're in use).
    private func switchTo(_ name: String, list: [VpnService], settings: VpnSettings, company: Set<String>) async -> Bool {
        guard settings.switchOthers else { return true }
        func stateOf(_ n: String) -> VpnState { list.first { $0.name == n }?.state ?? .unknown }
        var leaving: [(service: VpnService, sessions: Int, ours: Bool)] = []
        for (n, o) in owned where n != name {
            if o.sessions.isEmpty && isDown(stateOf(n)) { owned[n] = nil } else { leaving.append((o.service, o.sessions.count, true)) }
        }
        for v in list where v.name != name && owned[v.name] == nil && company.contains(v.name) {
            if v.state == .connected || v.state == .connecting { leaving.append((v, 0, false)) }
        }
        for l in leaving where settings.askSwitch && (l.sessions > 0 || !l.ours) {
            if !(await ops.confirmSwitch(name: name, other: l.service.name, sessions: l.sessions)) { return false }
        }
        for l in leaving {
            ops.log("vpn \"\(l.service.name)\" stop: switching to \"\(name)\"")
            await ops.stop(l.service)
            owned[l.service.name] = nil
            _ = await waitFor(l.service, timeout: 10, isDown)
        }
        return true
    }

    /// The VPN did not come up: remembered for the requests that were waiting for it.
    private func fail(_ name: String, _ error: String) -> VpnReady {
        failed[name] = (Date(), error)
        return VpnReady(error: error, fresh: false)
    }

    enum Dial { case connected, timeout, cancelled, gaveUp }

    /// Wait for the VPN to connect — until the timeout, until the session is cancelled, or until
    /// macOS gives the dialling up (the state was "connecting" and is "disconnected" again).
    private func waitConnected(_ v: VpnService, session: String) async -> Dial {
        let until = Date().addingTimeInterval(connectTimeout)
        var dialling = false
        while Date() < until {
            if cancelled.contains(session) { return .cancelled }
            let s = await ops.status(v)
            if s == .connected { return .connected }
            if s == .connecting { dialling = true } else if dialling && isDown(s) { return .gaveUp }
            try? await Task.sleep(nanoseconds: UInt64(statusPoll * 1e9))
        }
        return cancelled.contains(session) ? .cancelled : .timeout
    }

    private func waitFor(_ v: VpnService, timeout: TimeInterval, _ ok: (VpnState) -> Bool) async -> Bool {
        let until = Date().addingTimeInterval(timeout)
        while Date() < until {
            if ok(await ops.status(v)) { return true }
            try? await Task.sleep(nanoseconds: UInt64(statusPoll * 1e9))
        }
        return false
    }

    private func waitRoute(_ name: String, host: String, before: String?) async {
        let t0 = Date()
        while true {
            let now = await ops.routeInterface(host)
            if let now, now != before {
                ops.log("vpn \"\(name)\": route to \(host) via \(now) (was \(before ?? "none"))")
                return
            }
            if Date().timeIntervalSince(t0) >= routeWait { break }
            try? await Task.sleep(nanoseconds: UInt64(routePoll * 1e9))
        }
        ops.log("vpn \"\(name)\": route to \(host) unchanged after \(Int(routeWait)) s, connecting anyway")
    }

    /// The first connection after the VPN came up got no answer and is tried once more.
    public func retrying(_ session: String) {
        if let name = owned.first(where: { $0.value.sessions.contains(session) })?.key {
            onStep?(session, VpnStep(name: name, done: true, retry: true))
        }
    }

    /// A session ended: disconnect its VPN when no other session uses it (if enabled).
    /// Returns the VPNs that were stopped.
    @discardableResult
    public func release(_ session: String, settings: VpnSettings) async -> [String] {
        onStep?(session, nil)
        joining.remove(session)
        if pending.contains(session) { cancelled.insert(session); return [] }
        var stopped: [String] = []
        for (name, o) in owned where o.sessions.contains(session) {
            owned[name]!.sessions.remove(session)
            if owned[name]!.sessions.isEmpty && settings.disconnectAfterLast {
                owned[name] = nil
                ops.log("vpn \"\(name)\" stop: its last session ended")
                await ops.stop(o.service)
                stopped.append(name)
            }
        }
        return stopped
    }

    /// Disconnect from the tab bar, whoever connected the VPN.
    public func disconnect(_ name: String) async {
        let service: VpnService?
        if let o = owned[name] { service = o.service } else { service = (try? await ops.list())?.first { $0.name == name } }
        guard let service else { return }
        owned[name] = nil
        ops.log("vpn \"\(name)\" stop: from the tab bar")
        await ops.stop(service)
    }

    /// Connected VPN names; forgets owned VPNs that went down with no session left.
    public func refresh() async -> [String]? {
        guard let list = try? await ops.list() else { return nil }
        for (name, o) in owned where o.sessions.isEmpty {
            let v = list.first { $0.name == name }
            if v == nil || isDown(v!.state) { owned[name] = nil }
        }
        return list.filter { $0.state == .connected }.map(\.name)
    }

    public func quit(settings: VpnSettings) async {
        guard settings.disconnectOnQuit else { return }
        for o in owned.values { await ops.stop(o.service) }
        owned = [:]
    }
}

func isDown(_ s: VpnState) -> Bool { s == .disconnected || s == .invalid }

extension String {
    /// A VPN service name as shown: macOS keeps spaces at its edges if it was named so; the name
    /// itself (used to find the service) is left as it is.
    public var vpnShown: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
