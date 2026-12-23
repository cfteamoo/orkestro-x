import Foundation
import XCTest

@testable import OrkestroCore
@testable import OrkestroNet

final class VpnParseTests: XCTestCase {
    func testListAndNames() {
        let nc = """
            Available network connection services in the current set (*=enabled):
            * (Connected)      5D0B9A3C-1A2B-4C5D-8E9F-0123456789AB PPP --> L2TP       "Office 10 VPN"                  [PPP:L2TP]
            * (Disconnected)   6D0B9A3C-1A2B-4C5D-8E9F-0123456789AB IPSec              "A very long company VPN na..."  [IPSec]
            * (Disconnected)   7D0B9A3C-1A2B-4C5D-8E9F-0123456789AB PPP --> Modem      "USB Modem"                      [PPP:Modem]
            * (Connecting)     8D0B9A3C-1A2B-4C5D-8E9F-0123456789AB VPN (com.wireguard) "Office 2 VPN"                  [VPN:com.wireguard.macos]
            """
        let services = "An asterisk (*) denotes that a network service is disabled.\nWi-Fi\n*A very long company VPN name here\nOffice 10 VPN\nOffice 2 VPN\n"
        let list = VpnParse.merge(nc: nc, services: services)
        XCTAssertEqual(list.map(\.name), ["A very long company VPN name here", "Office 2 VPN", "Office 10 VPN"])
        XCTAssertEqual(list.first { $0.name == "Office 10 VPN" }?.state, .connected)
        XCTAssertTrue(list.first { $0.name == "Office 10 VPN" }!.isL2tp)
        XCTAssertEqual(list.first { $0.name == "Office 2 VPN" }?.state, .connecting)
    }

    /// scutil cuts long names to its column and drops the closing quote with them; such services
    /// were missing from every list. (The shape of real output; every name and id is made up.)
    func testNamesCutWithoutClosingQuote() {
        let nc = """
            Available network connection services in the current set (*=enabled):
            * (Disconnected)   1A2B3C4D-1111-4222-8333-444455556666 PPP --> L2TP       "Gateway RB5009 rack 3 data centre North (AB-17 [PPP:L2TP]
            * (Disconnected)   2B3C4D5E-1111-4222-8333-444455556666 PPP --> L2TP       "Ромашка - основной сервер (AB-2 [PPP:L2TP]
            * (Connected)      5D0B9A3C-1A2B-4C5D-8E9F-0123456789AB PPP --> L2TP       "Office 10 VPN"                  [PPP:L2TP]
            """
        let services = """
            An asterisk (*) denotes that a network service is disabled.
            Wi-Fi
            Gateway RB5009 rack 3 data centre North (AB-17)
            Ромашка - основной сервер (AB-2)
            Office 10 VPN
            """
        let list = VpnParse.merge(nc: nc, services: services)
        XCTAssertEqual(list.map(\.name), ["Gateway RB5009 rack 3 data centre North (AB-17)", "Office 10 VPN", "Ромашка - основной сервер (AB-2)"])
        XCTAssertEqual(list.first { $0.name.hasPrefix("Gateway") }?.id, "1A2B3C4D-1111-4222-8333-444455556666")
        XCTAssertTrue(list.first { $0.name.hasPrefix("Gateway") }!.isL2tp)
        XCTAssertEqual(list.first { $0.name == "Office 10 VPN" }?.state, .connected)
        // Without networksetup's list the cut name is still shown, marked as cut.
        XCTAssertEqual(VpnParse.merge(nc: nc, services: "").first { $0.id.hasPrefix("1A2B") }?.name,
                       "Gateway RB5009 rack 3 data centre North (AB-17…")
    }

    func testShownNameDropsEdgeSpaces() {
        XCTAssertEqual(" Ромашка (AB-03) ".vpnShown, "Ромашка (AB-03)")
        XCTAssertEqual("Office VPN".vpnShown, "Office VPN")
    }

    func testStatusAndRoute() {
        XCTAssertEqual(VpnParse.status("Connected\nExtended Status <dictionary> {"), .connected)
        XCTAssertEqual(VpnParse.routeInterface("   route to: 10.0.0.5\n  interface: ppp0\n flags: <UP>"), "ppp0")
        XCTAssertNil(VpnParse.routeInterface("route: writing to routing socket: not in table"))
    }
}

/// System stand-in: VPNs connect after one status poll; the route moves to ppp0 once connected.
final class FakeOps: VpnOps, @unchecked Sendable {
    let lock = NSLock()
    var states: [String: VpnState]
    var answer = true
    var asked: [String] = []
    var stopped: [String] = []
    var started: [String] = []

    init(_ states: [String: VpnState]) { self.states = states }

    private func with<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }

    func list() async throws -> [VpnService] {
        with { states.map { VpnService(id: $0.key, name: $0.key, type: "IPSec", state: $0.value) } }
    }
    func status(_ v: VpnService) async -> VpnState { with { states[v.name] ?? .unknown } }
    func start(_ v: VpnService) async throws { with { started.append(v.name); states[v.name] = .connected } }
    func stop(_ v: VpnService) async { with { stopped.append(v.name); states[v.name] = .disconnected } }
    func routeInterface(_ host: String) async -> String? { with { states.values.contains(.connected) ? "ppp0" : "en0" } }
    func confirmSwitch(name: String, other: String, sessions: Int) async -> Bool { with { asked.append(other); return answer } }
    func log(_ line: String) {}
}

final class VpnEngineTests: XCTestCase {
    func engine(_ ops: FakeOps) async -> VpnEngine {
        let e = VpnEngine(ops: ops)
        await e.setTiming(connect: 2, statusPoll: 0.01, routeWait: 0.1, routePoll: 0.01)
        return e
    }

    func testStartsAndReleases() async {
        let ops = FakeOps(["A": .disconnected])
        let e = await engine(ops)
        let r = await e.ensure("A", session: "s1", host: "h", settings: VpnSettings(), company: ["A"])
        XCTAssertEqual(r, VpnReady(error: nil, fresh: true))
        let r2 = await e.ensure("A", session: "s2", host: "h", settings: VpnSettings(), company: ["A"])
        XCTAssertEqual(r2.fresh, false)
        let first = await e.release("s1", settings: VpnSettings())
        XCTAssertEqual(first, [])
        let second = await e.release("s2", settings: VpnSettings())
        XCTAssertEqual(second, ["A"])
        XCTAssertEqual(ops.stopped, ["A"])
    }

    func testSwitchAsksAndCanBeCancelled() async {
        let ops = FakeOps(["A": .connected, "B": .disconnected, "Personal": .connected])
        let e = await engine(ops)
        ops.answer = false
        let r = await e.ensure("B", session: "s1", host: "h", settings: VpnSettings(), company: ["A", "B"])
        XCTAssertNotNil(r.error)
        XCTAssertEqual(ops.asked, ["A"])
        XCTAssertEqual(ops.stopped, [])
        ops.answer = true
        let r2 = await e.ensure("B", session: "s1", host: "h", settings: VpnSettings(), company: ["A", "B"])
        XCTAssertNil(r2.error)
        XCTAssertEqual(ops.stopped, ["A"]) // the personal VPN stays
    }

    func testNoSwitchWhenOff() async {
        let ops = FakeOps(["A": .connected, "B": .disconnected])
        let e = await engine(ops)
        var s = VpnSettings()
        s.switchOthers = false
        _ = await e.ensure("B", session: "s1", host: "h", settings: s, company: ["A", "B"])
        XCTAssertEqual(ops.stopped, [])
    }

    /// "Connect With" another program: the VPN comes up and is nobody's. It stays when the app
    /// quits; a tab that uses it later makes it that tab's, and it goes down after that tab.
    func testBroughtUpForAnotherProgram() async {
        let ops = FakeOps(["A": .disconnected])
        let e = await engine(ops)
        let r = await e.bringUp("A", host: "h", settings: VpnSettings(), company: ["A"])
        XCTAssertNil(r.error)
        XCTAssertEqual(ops.started, ["A"])
        var owned = await e.ownedNames
        XCTAssertEqual(owned, [])
        // Already up: nothing is dialled again.
        _ = await e.bringUp("A", host: "h", settings: VpnSettings(), company: ["A"])
        XCTAssertEqual(ops.started, ["A"])
        await e.quit(settings: VpnSettings())
        XCTAssertEqual(ops.stopped, [])

        _ = await e.ensure("A", session: "s1", host: "h", settings: VpnSettings(), company: ["A"])
        owned = await e.ownedNames
        XCTAssertEqual(owned, ["A"])
        let stopped = await e.release("s1", settings: VpnSettings())
        XCTAssertEqual(stopped, ["A"])
    }

    /// A tab that comes back by itself goes through its VPN when that is up, and never dials it
    /// or takes another company's down.
    func testJoinsOnlyAVpnThatIsUp() async {
        let ops = FakeOps(["A": .disconnected, "B": .connected])
        let e = await engine(ops)
        var up = await e.join("A", session: "s1")
        XCTAssertFalse(up)
        up = await e.join("Gone", session: "s1")
        XCTAssertFalse(up)
        XCTAssertEqual(ops.started, [])
        XCTAssertEqual(ops.stopped, [])
        XCTAssertEqual(ops.asked, [])

        // "Reconnect" on one tab brings it up; the other joins and holds it as well.
        var s = VpnSettings()
        s.switchOthers = false
        _ = await e.ensure("A", session: "s2", host: "h", settings: s, company: ["A", "B"])
        up = await e.join("A", session: "s1")
        XCTAssertTrue(up)
        XCTAssertEqual(ops.started, ["A"])
        let first = await e.release("s2", settings: s)
        XCTAssertEqual(first, [])
        let last = await e.release("s1", settings: s)
        XCTAssertEqual(last, ["A"])
    }

    /// A tab that waits for its VPN holds nothing: the engine doesn't stop the VPN for it, and
    /// doesn't ask about it when another company's VPN is needed.
    func testATabThatWaitsHoldsNothing() async {
        let ops = FakeOps(["A": .disconnected, "B": .disconnected])
        let e = await engine(ops)
        _ = await e.ensure("A", session: "s1", host: "h", settings: VpnSettings(), company: ["A", "B"])
        ops.states["A"] = .disconnected
        await e.leave("s1")
        XCTAssertEqual(ops.stopped, [])
        let r = await e.ensure("B", session: "s2", host: "h", settings: VpnSettings(), company: ["A", "B"])
        XCTAssertNil(r.error)
        XCTAssertEqual(ops.asked, [])
        XCTAssertEqual(ops.stopped, [])
        let owned = await e.ownedNames
        XCTAssertEqual(owned, ["B"])
    }

    func testTakesOverManualVpnAndStopsOnQuit() async {
        let ops = FakeOps(["A": .connected])
        let e = await engine(ops)
        _ = await e.ensure("A", session: "s1", host: "h", settings: VpnSettings(), company: ["A"])
        let owned = await e.ownedNames
        XCTAssertEqual(owned, ["A"])
        await e.quit(settings: VpnSettings())
        XCTAssertEqual(ops.stopped, ["A"])
    }
}
