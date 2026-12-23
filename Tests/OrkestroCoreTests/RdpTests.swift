import Foundation
import XCTest

@testable import OrkestroCore
@testable import OrkestroNet

final class TabTitleTests: XCTestCase {
    func testUserInTheTabsName() {
        XCTAssertEqual(TabTitle.withUser("Server", user: "user9"), "Server (user9)")
        XCTAssertEqual(TabTitle.withUser("Server", user: "ACME\\user9"), "Server (user9)")
        XCTAssertEqual(TabTitle.withUser("Server", user: "acme/user9"), "Server (user9)")
        XCTAssertEqual(TabTitle.withUser("Server", user: "user9@example.test"), "Server (user9@example.test)")
        XCTAssertEqual(TabTitle.withUser("Server", user: "  "), "Server")
        XCTAssertEqual(TabTitle.withUser("Server", user: "ACME\\"), "Server (ACME\\)")
    }
}

final class RdpEndReasonTests: XCTestCase {
    func testKinds() {
        XCTAssertEqual(RdpEndReason.kind("ERRINFO_DISCONNECTED_BY_OTHER_CONNECTION 0x00000005"), .otherLogon)
        XCTAssertEqual(RdpEndReason.kind("ERRINFO_RPC_INITIATED_DISCONNECT 0x00000001"), .disconnected)
        XCTAssertEqual(RdpEndReason.kind("ERRINFO_RPC_INITIATED_LOGOFF 0x00000002"), .loggedOff)
        XCTAssertEqual(RdpEndReason.kind("ERRINFO_IDLE_TIMEOUT 0x00000003"), .idle)
        XCTAssertEqual(RdpEndReason.kind("ERRINFO_LOGON_TIMEOUT 0x00000004"), .timeLimit)
        XCTAssertEqual(RdpEndReason.kind("ERRINFO_OUT_OF_MEMORY 0x00000006"), .memory)
        XCTAssertEqual(RdpEndReason.kind("ERRINFO_SERVER_DENIED_CONNECTION 0x00000007"), .denied)
        XCTAssertEqual(RdpEndReason.kind("ERRINFO_LICENSE_NO_LICENSE_SERVER 0x00000101"), .license)
        XCTAssertEqual(RdpEndReason.kind("ERRINFO_LOGOFF_BY_USER 0x0000000c"), .byUser)
        XCTAssertEqual(RdpEndReason.kind("ERRINFO_RPC_INITIATED_DISCONNECT_BY_USER 0x0000000b"), .byUser)
        XCTAssertEqual(RdpEndReason.kind("ERRINFO_UNKNOWN 0x00000042"), .unknown)
        XCTAssertEqual(RdpEndReason.kind(""), .unknown)
    }

    func testText() {
        // The user ended it themselves: nothing is said.
        XCTAssertNil(RdpEndReason.text("ERRINFO_LOGOFF_BY_USER 0x0000000c"))
        // Every other kind has its line in both languages.
        for kind in RdpEndReason.Kind.allCases where kind != .byUser {
            XCTAssertNotNil(L.en["rdpEnd.\(kind.rawValue)"], kind.rawValue)
            XCTAssertNotNil(L.ru["rdpEnd.\(kind.rawValue)"], kind.rawValue)
        }
        // An unknown one is shown by its name, or by its code when the library has no name.
        XCTAssertTrue(RdpEndReason.text("ERRINFO_SERVER_DWM_CRASH 0x00000010")?.contains("ERRINFO_SERVER_DWM_CRASH") == true)
        XCTAssertTrue(RdpEndReason.text("ERRINFO_UNKNOWN 0x00000042")?.contains("0x00000042") == true)
    }
}

final class RdpReturnTests: XCTestCase {
    /// The line dropped, the VPN and the network are there: 5 attempts, 5 seconds apart.
    func testFiveAttempts() {
        var plan = RdpReturn()
        plan.dropped(now: 1000)
        XCTAssertEqual(plan.next(need: nil, now: 1000), .attempt(1))
        // Failed at once: the next one waits for its time.
        XCTAssertEqual(plan.next(need: nil, now: 1001), .pause(4))
        XCTAssertEqual(plan.next(need: nil, now: 1005), .attempt(2))
        // An attempt that took longer than that: the next one follows at once.
        XCTAssertEqual(plan.next(need: nil, now: 1020), .attempt(3))
        XCTAssertEqual(plan.next(need: nil, now: 1025), .attempt(4))
        XCTAssertEqual(plan.next(need: nil, now: 1030), .attempt(5))
        XCTAssertEqual(plan.next(need: nil, now: 1031), .pause(4))
        XCTAssertEqual(plan.next(need: nil, now: 1035), .giveUp(nil))
    }

    /// Without its VPN a tab makes no attempts; it connects as soon as the VPN is there.
    func testWaitsForTheVpn() {
        var plan = RdpReturn()
        plan.dropped(now: 0)
        XCTAssertEqual(plan.next(need: .vpn("Acme"), now: 0), .wait(.vpn("Acme")))
        XCTAssertEqual(plan.next(need: .vpn("Acme"), now: 599), .wait(.vpn("Acme")))
        XCTAssertEqual(plan.next(need: nil, now: 599.5), .attempt(1))
    }

    func testStopsWaitingAfterTenMinutes() {
        var plan = RdpReturn()
        plan.dropped(now: 50)
        // First no network, then the network but no VPN: one wait.
        XCTAssertEqual(plan.next(need: .network, now: 50), .wait(.network))
        XCTAssertEqual(plan.next(need: .vpn("Acme"), now: 400), .wait(.vpn("Acme")))
        XCTAssertEqual(plan.next(need: .vpn("Acme"), now: 650), .giveUp(.vpn("Acme")))
    }

    /// A VPN that is dead but still shown as connected takes some attempts with it. Once macOS
    /// has noticed and the VPN is back, there are five again.
    func testAttemptsStartAnewAfterAWait() {
        var plan = RdpReturn()
        plan.dropped(now: 0)
        for n in 1...4 { XCTAssertEqual(plan.next(need: nil, now: Double(n) * 15), .attempt(n)) }
        XCTAssertEqual(plan.next(need: .vpn("Acme"), now: 75), .wait(.vpn("Acme")))
        for n in 1...5 { XCTAssertEqual(plan.next(need: nil, now: 76 + Double(n) * 15), .attempt(n)) }
        XCTAssertEqual(plan.next(need: nil, now: 200), .giveUp(nil))
    }

    /// A server that throws the user out right after every logon is not tried without end; a
    /// session that held is a new story.
    func testASessionThatDoesNotHold() {
        var plan = RdpReturn()
        var now = 0.0
        plan.dropped(now: now)
        for n in 1...5 {
            XCTAssertEqual(plan.next(need: nil, now: now), .attempt(n))
            plan.connected(now: now + 1)
            now += 10
            plan.dropped(now: now)
        }
        XCTAssertEqual(plan.next(need: nil, now: now), .giveUp(nil))

        plan = RdpReturn()
        plan.dropped(now: 0)
        XCTAssertEqual(plan.next(need: nil, now: 0), .attempt(1))
        plan.connected(now: 1)
        plan.dropped(now: 100)
        XCTAssertEqual(plan.next(need: nil, now: 100), .attempt(1))
    }

    /// The tab comes back only from a line that broke.
    func testWhatIsADrop() {
        XCTAssertTrue(RdpReturn.isDrop("The connection transport layer failed. (ERRCONNECT_CONNECT_TRANSPORT_FAILED, 0x0002000d)"))
        XCTAssertTrue(RdpReturn.isDrop("Something new (ERRCONNECT_SOMETHING, 0x00020099)"))
        XCTAssertFalse(RdpReturn.isDrop(nil))
        XCTAssertFalse(RdpReturn.isDrop(""))
        XCTAssertFalse(RdpReturn.isDrop("Disconnected by another connection. (ERRINFO_DISCONNECTED_BY_OTHER_CONNECTION, 0x00010005)"))
        XCTAssertFalse(RdpReturn.isDrop("Logon failed (ERRCONNECT_LOGON_FAILURE, 0x00020014)"))
    }

    /// A login the server refuses is not sent again and again.
    func testWhatIsARefusal() {
        for name in ["LOGON_FAILURE", "WRONG_PASSWORD", "ACCOUNT_LOCKED_OUT", "PASSWORD_EXPIRED", "PASSWORD_MUST_CHANGE",
                     "ACCOUNT_DISABLED", "ACCOUNT_RESTRICTION", "LOGON_TYPE_NOT_GRANTED"] {
            XCTAssertTrue(RdpReturn.isRefusal("x (ERRCONNECT_\(name), 0x00020001)"), name)
        }
        for name in ["CONNECT_FAILED", "CONNECT_TRANSPORT_FAILED", "DNS_NAME_NOT_FOUND", "TLS_CONNECT_FAILED"] {
            XCTAssertFalse(RdpReturn.isRefusal("x (ERRCONNECT_\(name), 0x00020001)"), name)
        }
    }
}

final class RdpFileTests: XCTestCase {
    func testAddressAndPortOnly() {
        XCTAssertEqual(RdpFile.text(host: "server.example.test", port: 3389), "full address:s:server.example.test:3389\r\n")
        XCTAssertEqual(RdpFile.text(host: " 192.0.2.10 ", port: 3390), "full address:s:192.0.2.10:3390\r\n")
        XCTAssertEqual(RdpFile.text(host: "2001:db8::1", port: 3389), "full address:s:[2001:db8::1]:3389\r\n")
        XCTAssertEqual(RdpFile.text(host: "[2001:db8::1]", port: 3389), "full address:s:[2001:db8::1]:3389\r\n")
    }

    func testFileName() {
        XCTAssertEqual(RdpFile.fileName(for: "Acme: server/1"), "Acme- server-1.rdp")
        XCTAssertEqual(RdpFile.fileName(for: " . "), "connection.rdp")
        XCTAssertEqual(RdpFile.fileName(for: "Ромашка"), "Ромашка.rdp")
        XCTAssertEqual(RdpFile.fileName(for: String(repeating: "a", count: 200)), String(repeating: "a", count: 80) + ".rdp")
    }
}

final class RdpProtocolTests: XCTestCase {
    func testReaderAcrossChunks() {
        var r = RdpFrameReader()
        var tilePayload: [UInt8] = RdpProtocol.be16(3)
        tilePayload += RdpProtocol.be16(4)
        tilePayload += RdpProtocol.be16(1)
        tilePayload += RdpProtocol.be16(2)
        tilePayload += [1, 2, 3, 255, 5, 6, 7, 255]
        var sizePayload: [UInt8] = RdpProtocol.be16(1920)
        sizePayload += RdpProtocol.be16(1080)
        var all = RdpProtocol.message(1, sizePayload)
        all += RdpProtocol.message(2, tilePayload)
        all += RdpProtocol.message(14, [])
        // One byte at a time.
        var events: [RdpEvent] = []
        for b in all {
            r.push(Data([b]))
            while let m = r.next() { events.append(RdpProtocol.event(type: m.type, payload: m.payload)) }
        }
        XCTAssertEqual(events, [
            .size(width: 1920, height: 1080),
            .tile(x: 3, y: 4, width: 1, height: 2, rgba: Data([1, 2, 3, 255, 5, 6, 7, 255])),
            .frameEnd
        ])
        XCTAssertEqual(r.buffered, 0)
    }

    func testHelperMessages() {
        func ev(_ t: UInt8, _ p: [UInt8]) -> RdpEvent { RdpProtocol.event(type: t, payload: Data(p)) }
        XCTAssertEqual(ev(9, Array("connected".utf8)), .log("connected"))
        XCTAssertEqual(ev(4, Array("текст".utf8)), .clipboard("текст"))
        XCTAssertEqual(ev(6, RdpProtocol.be32(7)), .cursorSet(id: 7))
        XCTAssertEqual(ev(18, RdpProtocol.be32(7)), .cursorGone(id: 7))
        XCTAssertEqual(ev(7, []), .cursorHide)
        var cursor: [UInt8] = RdpProtocol.be32(9)
        cursor += RdpProtocol.be16(1)
        cursor += RdpProtocol.be16(1)
        cursor += [0, 0, 0, 0, 0, 0, 0, 255]
        XCTAssertEqual(ev(5, cursor), .cursorNew(id: 9, width: 1, height: 1, hotX: 0, hotY: 0, rgba: Data([0, 0, 0, 255])))
        var progress: [UInt8] = [1]
        progress += RdpProtocol.be32(2)
        progress += RdpProtocol.be32(5)
        progress += [0, 0, 0, 0]
        progress += RdpProtocol.be32(100)
        progress += [0, 0, 0, 0]
        progress += RdpProtocol.be32(400)
        XCTAssertEqual(ev(11, progress), .fileProgress(upload: true, index: 2, count: 5, done: 100, total: 400))
        XCTAssertEqual(ev(17, Array("srv.test\n3389\n0\n-----BEGIN CERTIFICATE-----\nAAA\n-----END CERTIFICATE-----".utf8)),
                       .certificate(host: "srv.test", port: 3389, pem: "-----BEGIN CERTIFICATE-----\nAAA\n-----END CERTIFICATE-----"))
        XCTAssertEqual(ev(16, [1]), .imageRequest(dib: true))
        XCTAssertEqual(ev(2, [0, 1]), .unknown(type: 2)) // too short
    }

    func testInputMessages() {
        XCTAssertEqual([UInt8](RdpProtocol.mouse(flags: RdpInput.ptrMove, x: 300, y: 2)), [1, 0, 0, 0, 6, 0x08, 0x00, 0x01, 0x2C, 0, 2])
        XCTAssertEqual([UInt8](RdpProtocol.wheel(delta: -120, horizontal: false)), [5, 0, 0, 0, 3, 0xFF, 0x88, 0])
        XCTAssertEqual([UInt8](RdpProtocol.resize(width: 2560, height: 1440, desktopScale: 200, deviceScale: 180)),
                       [3, 0, 0, 0, 8, 0x0A, 0x00, 0x05, 0xA0, 0, 200, 0, 180])
        XCTAssertEqual([UInt8](RdpProtocol.syncLocks(capsLock: true)), [10, 0, 0, 0, 4, 0, 0, 0, 6])
        XCTAssertEqual([UInt8](RdpProtocol.certAnswer(false)), [14, 0, 0, 0, 1, 0])
        XCTAssertEqual([UInt8](RdpProtocol.picture(false)), [16, 0, 0, 0, 1, 0])
        XCTAssertEqual([UInt8](RdpProtocol.picture(true)), [16, 0, 0, 0, 1, 1])
        XCTAssertEqual(RdpInput.ctrlAltDel().count, 6)
        XCTAssertNil(RdpProtocol.clipboard(String(repeating: "x", count: RdpProtocol.maxClipboardBytes + 1)))
    }
}

final class RdpConfigTests: XCTestCase {
    func testDisplayAndOptions() {
        var settings = Settings()
        settings.set("rdpHighDpi", true)
        var n = Node(kind: .rdp, name: "srv", parentId: nil, order: 0)
        n.setOnOff("nla", false)
        n.raw["colorDepth"] = 16
        n.raw["perf"] = .object(["wallpaper": "off"])
        let d = RdpDisplay(node: n, settings: settings)
        XCTAssertTrue(d.hidpi)
        XCTAssertFalse(d.nla)
        XCTAssertEqual(d.colorDepth, 16)
        XCTAssertEqual(d.zoom, 100)
        let perf = RdpConfig.perf(n, settings: settings)
        XCTAssertEqual(perf[.wallpaper], false)
        XCTAssertEqual(perf[.font], true)
        let g = RdpConfig.geometry(width: 1001, height: 700, backingScale: 2, display: d)
        XCTAssertEqual([g.width, g.height, g.desktopScale, g.deviceScale], [2002, 1400, 200, 180])
        XCTAssertFalse(g.fixed)
        let opts = RdpConfig.helperOptions(gfx: "auto", perf: perf, geometry: g, display: d, retry: true)
        XCTAssertEqual(opts, "gfx=auto;font=1;comp=1;themes=1;wallpaper=0;menuanim=1;fulldrag=1;dsf=200;devsf=180;bpp=16;clip=1;snd=local;nla=0;retry=1")
    }

    func testGeometry() {
        var d = RdpDisplay(node: nil, settings: Settings())
        // Normal: one remote pixel per point, even width.
        var g = RdpConfig.geometry(width: 1001.5, height: 700.2, backingScale: 2, display: d)
        XCTAssertEqual([g.width, g.height, g.desktopScale], [1002, 701, 100])
        // Picture scale 150 % without High DPI: Windows scale 150, same pixels per point ×1.
        d.zoom = 150
        g = RdpConfig.geometry(width: 1000, height: 700, backingScale: 2, display: d)
        XCTAssertEqual([g.width, g.height, g.desktopScale], [1000, 700, 150])
        // Below 100 %: more pixels instead.
        d.zoom = 50
        g = RdpConfig.geometry(width: 1000, height: 700, backingScale: 1, display: d)
        XCTAssertEqual([g.width, g.height, g.desktopScale], [2000, 1400, 100])
        d.resolution = "1920x1080"
        g = RdpConfig.geometry(width: 10, height: 10, backingScale: 2, display: d)
        XCTAssertEqual([g.width, g.height], [1920, 1080])
        XCTAssertTrue(g.fixed)
    }

    func testGfxInheritanceModsInput() {
        var folder = Node(id: "F", kind: .folder, name: "Co", parentId: nil, order: 0)
        folder.setOption("gfx", "classic")
        var n = Node(kind: .rdp, name: "srv", parentId: "F", order: 0)
        XCTAssertEqual(RdpConfig.gfx([folder, n], id: n.id, settings: Settings()), "classic")
        n.setOption("gfx", "noh264")
        XCTAssertEqual(RdpConfig.gfx([folder, n], id: n.id, settings: Settings()), "noh264")
        XCTAssertEqual(RdpConfig.mods(n, settings: Settings())[.cmd], .ctrl)
        n.raw["mods"] = .object(["cmd": "win"])
        XCTAssertEqual(RdpConfig.mods(n, settings: Settings())[.cmd], .win)
        XCTAssertEqual(RdpConfig.input(n, settings: Settings()), .keys)
        n.setOption("input", "chars")
        XCTAssertEqual(RdpConfig.input(n, settings: Settings()), .chars)
    }

    func testKeysAndWheel() {
        XCTAssertEqual(RdpKeys.scan(0x00, iso: false), .init(0x1E)) // A
        XCTAssertEqual(RdpKeys.scan(0x7E, iso: false), .init(0x48, ext: true)) // ↑
        XCTAssertEqual(RdpKeys.scan(0x32, iso: false), .init(0x29)) // ` on ANSI
        // ISO: the key left of 1 sends ` ; the key between Shift and Z sends the 102nd key.
        XCTAssertEqual(RdpKeys.scan(0x0A, iso: true), .init(0x29))
        XCTAssertEqual(RdpKeys.scan(0x32, iso: true), .init(0x56))
        XCTAssertNil(RdpKeys.scan(0x38, iso: false)) // Shift goes through modifier()
        XCTAssertEqual(RdpKeys.modifier(0x36)?.key, .cmd)
        XCTAssertEqual(RdpKeys.modifier(0x36)?.right, true)
        XCTAssertEqual(RdpKeys.modifierScan(.win, right: false), .init(0x5B, ext: true))
        XCTAssertNil(RdpKeys.modifierScan(.none, right: false))

        var w = WheelAccumulator(pointsPerNotch: 30)
        XCTAssertEqual(w.feed(10, discrete: false), 0)
        XCTAssertEqual(w.feed(25, discrete: false), 1)
        XCTAssertEqual(w.feed(-5, discrete: false), 0) // direction change starts over
        XCTAssertEqual(w.feed(-70, discrete: false), -2)
        XCTAssertEqual(w.feed(-0.5, discrete: true), -1)
    }
}

final class RdpHelperProcessTests: XCTestCase {
    func testHelperEnvironmentIsOnlyWhatItNeeds() {
        let l = RdpHelperProcess.Launch(executable: URL(fileURLWithPath: "/x"), host: "h", port: 3389, user: "u", domain: "",
                                        password: "secret", width: 800, height: 600, options: "gfx=auto",
                                        writable: "/tmp/clip", hidden: ["/a", "/b"])
        let env = RdpHelperProcess.environment(for: l, from: [
            "HOME": "/Users/testuser", "TMPDIR": "/tmp/t", "LANG": "ru_RU.UTF-8",
            "SSH_AUTH_SOCK": "/tmp/agent", "API_TOKEN": "x", "DYLD_INSERT_LIBRARIES": "/tmp/lib",
        ])
        XCTAssertEqual(env, [
            "HOME": "/Users/testuser", "TMPDIR": "/tmp/t", "LANG": "ru_RU.UTF-8",
            "ORK_RDP_OPTS": "gfx=auto", "ORK_RDP_BOX": "/tmp/clip", "ORK_RDP_HIDE": "/a\n/b", "WLOG_LEVEL": "INFO",
        ])
        XCTAssertFalse(env.values.contains("secret"))
        XCTAssertEqual(RdpProtocol.password("ab"), Data([15, 0, 0, 0, 2, 97, 98]))
    }

    /// A stand-in helper that echoes what it gets: our messages come back as helper messages.
    func testEchoHelper() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("orkx-rdp-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = dir.appendingPathComponent("helper.sh")
        // The password is the first message (5 bytes of header, then the text) and is not in
        // the environment.
        let lines = ["#!/bin/sh", "dd bs=1 count=5 >/dev/null 2>&1", "pw=$(dd bs=1 count=6 2>/dev/null)",
                     "printf 'pw=%s env=%s\\n' \"$pw\" \"${ORK_RDP_PW:-none}\" >&2", "exec cat"]
        try (lines.joined(separator: "\n") + "\n").write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let p = RdpHelperProcess()
        let got = Locked<[RdpEvent]>([])
        let exited = expectation(description: "exit")
        let echoed = expectation(description: "echo")
        p.onEvent = { e in
            got.mutate { $0.append(e) }
            if got.value.count == 2 { echoed.fulfill() }
        }
        p.onExit = { status, log in
            XCTAssertEqual(status, 0)
            XCTAssertEqual(log, ["pw=secret env=none"])
            exited.fulfill()
        }
        try p.start(.init(executable: script, host: "h", port: 3389, user: "u", domain: "", password: "secret",
                          width: 800, height: 600, options: "gfx=auto"))
        p.send(RdpProtocol.message(4, Array("привет".utf8)))
        p.send(RdpProtocol.message(9, Array("connected".utf8)))
        wait(for: [echoed], timeout: 5)
        XCTAssertEqual(got.value, [.clipboard("привет"), .log("connected")])
        p.stop()
        wait(for: [exited], timeout: 5)
    }
}
