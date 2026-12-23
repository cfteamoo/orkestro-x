#if os(macOS)
import AppKit
import Observation
import OrkestroCore

/// Runs a command and returns its standard output (empty on failure).
func runCommand(_ path: String, _ args: [String], timeout: TimeInterval = 15) async -> (status: Int32, out: String) {
    await withCheckedContinuation { cont in
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        p.terminationHandler = { proc in
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            cont.resume(returning: (proc.terminationStatus, String(decoding: data, as: UTF8.self)))
        }
        do {
            try p.run()
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { p.terminate() } }
        } catch {
            cont.resume(returning: (-1, ""))
        }
    }
}

/// The real system: scutil / networksetup / route.
struct SystemVpnOps: VpnOps {
    func list() async throws -> [VpnService] {
        async let nc = runCommand("/usr/sbin/scutil", ["--nc", "list"])
        async let sv = runCommand("/usr/sbin/networksetup", ["-listallnetworkservices"])
        let (a, b) = await (nc, sv)
        return VpnParse.merge(nc: a.out, services: b.out)
    }

    func status(_ v: VpnService) async -> VpnState {
        VpnParse.status(await runCommand("/usr/sbin/scutil", ["--nc", "status", v.id]).out)
    }

    func start(_ v: VpnService) async throws {
        if v.isL2tp {
            _ = await runCommand("/usr/sbin/networksetup", ["-connectpppoeservice", v.name])
        } else {
            _ = await runCommand("/usr/sbin/scutil", ["--nc", "start", v.id])
        }
    }

    func stop(_ v: VpnService) async {
        if v.isL2tp {
            _ = await runCommand("/usr/sbin/networksetup", ["-disconnectpppoeservice", v.name])
        } else {
            _ = await runCommand("/usr/sbin/scutil", ["--nc", "stop", v.id])
        }
    }

    func routeInterface(_ host: String) async -> String? {
        let family = host.contains(":") ? ["-inet6"] : []
        let r = await runCommand("/sbin/route", ["-n", "get"] + family + [host], timeout: 3)
        return r.status == 0 ? VpnParse.routeInterface(r.out) : nil
    }

    func confirmSwitch(name: String, other: String, sessions: Int) async -> Bool {
        await outsideTask {
            let a = NSAlert()
            a.alertStyle = .warning
            a.messageText = L.t("vpn.switchQuestion", name.vpnShown)
            a.informativeText = sessions > 0 ? L.t("vpn.switchDetail", other.vpnShown, sessions) : L.t("vpn.switchDetailIdle", other.vpnShown)
            a.addButton(withTitle: L.t("vpn.switch"))
            a.addButton(withTitle: L.t("common.cancel"))
            return a.runModal() == .alertFirstButtonReturn
        }
    }

    func log(_ line: String) { Log.shared.info(line) }

    /// The Mac has a network when there is a default route (Wi-Fi off, cable out, no address:
    /// there is none). A network whose way to the internet is down still counts as one.
    func online() async -> Bool {
        let r = await runCommand("/sbin/route", ["-n", "get", "default"], timeout: 3)
        return r.status == 0 && VpnParse.routeInterface(r.out) != nil
    }
}

/// VPN state for the UI: connected VPNs (tab bar, Home), the service list, steps per session.
@MainActor
@Observable
final class VpnController {
    static let shared = VpnController()

    private(set) var connected: [String] = []
    private(set) var services: [VpnService] = []
    /// The list has come from macOS at least once (before that a stored name is not "not found").
    private(set) var servicesLoaded = false
    /// Progress per session tab.
    var steps: [String: VpnStep] = [:]

    let engine = VpnEngine(ops: SystemVpnOps())
    @ObservationIgnored private var watch: NetworkWatch?
    @ObservationIgnored private var settle: Task<Void, Never>?
    private var checks = 0

    private init() {
        Task { [engine] in
            await engine.setOnStep { session, step in
                Task { @MainActor in VpnController.shared.steps[session] = step }
            }
        }
        // macOS tells when the network changes; the timer is there in case it once doesn't.
        watch = NetworkWatch { MainActor.assumeIsolated { VpnController.shared.networkChanged() } }
        if watch == nil { Log.shared.warn("no word of network changes from macOS: VPNs are looked at every 15 s") }
        let every: TimeInterval = watch == nil ? 15 : 60
        let t = Timer.scheduledTimer(withTimeInterval: every, repeats: true) { _ in
            MainActor.assumeIsolated { VpnController.shared.refresh() }
        }
        t.tolerance = every / 6
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { VpnController.shared.refresh() }
        }
        refresh()
    }

    /// A change comes in several parts, and the VPN's own state may follow it a little later: the
    /// VPNs are looked at a second after the last part, and once more two seconds later. (Up to
    /// 1.2-beta4 two commands ran every 3 s, every 15 s behind other programs, and none while the
    /// window was minimized: a VPN that dropped then was not noticed.)
    private func networkChanged() {
        settle?.cancel()
        settle = Task {
            for wait in [1, 2] {
                try? await Task.sleep(for: .seconds(wait))
                if Task.isCancelled { return }
                refresh()
            }
        }
    }

    var settings: OrkestroCore.VpnSettings {
        let s = AppModel.shared.settings
        var v = OrkestroCore.VpnSettings()
        v.disconnectAfterLast = s.bool("vpnDisconnectAfterLast")
        v.disconnectOnQuit = s.bool("vpnDisconnectOnQuit")
        v.switchOthers = s.bool("vpnSwitchOthers")
        v.askSwitch = s.bool("vpnAskSwitch")
        return v
    }

    func refresh() {
        checks += 1
        let check = checks
        Task {
            guard let names = await engine.refresh(), check == checks else { return }
            apply(names)
        }
    }

    /// The connected list changed: a VPN that went away ends the sessions that go through it.
    private func apply(_ names: [String]) {
        guard names != connected else { return }
        let gone = connected.filter { !names.contains($0) }
        let came = names.filter { !connected.contains($0) }
        connected = names
        for name in gone { Sessions.shared.vpnDropped(name) }
        for name in came { Sessions.shared.vpnCameUp(name) }
    }

    /// Does this Mac have a network at all? One whose way to the internet is down counts as one.
    var online: Bool { watch?.online ?? true }

    /// A tab brings its session back: is its VPN up? Then the tab holds it again. Nothing is dialled.
    func join(_ name: String, session: String) async -> Bool {
        let up = await engine.join(name, session: session)
        // It is on the list of connected ones and is not connected: the list is old.
        if !up { refresh() }
        return up
    }

    /// The tab waits for its VPN and holds none.
    func leave(_ session: String) async { await engine.leave(session) }

    /// Is this VPN connected right now (asked fresh, not the last poll)?
    func isUp(_ name: String) async -> Bool {
        if let names = await engine.refresh() {
            apply(names)
            return names.contains(name)
        }
        return connected.contains(name)
    }

    func loadServices() {
        Task {
            if let list = try? await engine.ops.list() {
                if services != list { services = list }
                servicesLoaded = true
            }
        }
    }

    /// The names of this Mac's VPNs, asked fresh (nil when macOS doesn't answer); the list shown
    /// elsewhere is refreshed with it.
    func serviceNames() async -> [String]? {
        guard let list = try? await engine.ops.list() else { return nil }
        if services != list { services = list }
        servicesLoaded = true
        return list.map(\.name)
    }

    func disconnect(_ name: String) {
        connected.removeAll { $0 == name }
        Sessions.shared.vpnDropped(name)
        checks += 1
        Task {
            await engine.disconnect(name)
            refresh()
        }
    }

    /// Before a session connects: bring its VPN up. Returns an error text, or nil; fresh = just started.
    func ensure(_ name: String, session: String, host: String) async -> VpnReady {
        let company = Tree.companyVpns(AppModel.shared.nodes)
        let r = await engine.ensure(name, session: session, host: host, settings: settings, company: company)
        refresh()
        return r
    }

    /// For another program ("Connect With"): the VPN comes up and no tab is noted for it.
    func bringUp(_ name: String, host: String) async -> VpnReady {
        let company = Tree.companyVpns(AppModel.shared.nodes)
        let r = await engine.bringUp(name, host: host, settings: settings, company: company)
        refresh()
        return r
    }

    func retrying(_ session: String) { Task { await engine.retrying(session) } }

    func sessionEnded(_ session: String) {
        steps[session] = nil
        let s = settings
        Task {
            let stopped = await engine.release(session, settings: s)
            if !stopped.isEmpty {
                checks += 1
                connected.removeAll { stopped.contains($0) }
            }
            refresh()
        }
    }

    func quit() async { await engine.quit(settings: settings) }
}
#endif
