import Foundation
import XCTest

@testable import OrkestroCore
@testable import OrkestroNet

// Fake vault for the structure tests: "ciphertext" = plain text.
private func sec(_ p: String) -> Secret { Secret(ct: p, iv: "", tag: "") }
private func plain(_ s: Secret) -> String { s.ct }

// Synthetic file without real data: made-up addresses and passwords (real built-in-key ones).
private let sample = """
<?xml version="1.0" encoding="utf-8"?>
<RDMExport>
  <Connections>
    <Connection>
      <ConnectionType>Group</ConnectionType>
      <Group>Office\\Servers</Group>
      <ID>g1</ID>
      <Name>Servers</Name>
    </Connection>
    <Connection>
      <ConnectionType>RDPConfigured</ConnectionType>
      <Group>Office\\Servers</Group>
      <ID>c1</ID>
      <Name>DC01 &amp; co</Name>
      <Url>10.0.0.5:3390</Url>
      <RDP>
        <UserName>CORP\\admin</UserName>
        <SafePassword>\(Rdm.encodePassword("secret-rdp", kind: .rdp))</SafePassword>
        <OptimizeForRetinaDisplays>True</OptimizeForRetinaDisplays>
      </RDP>
    </Connection>
    <Connection>
      <ConnectionType>SSHShell</ConnectionType>
      <Group>Office</Group>
      <ID>c2</ID>
      <Name>gateway</Name>
      <Terminal>
        <Host>ssh.example.test</Host>
        <Port>2200</Port>
        <Username>root</Username>
        <SafePassword>\(Rdm.encodePassword("secret-ssh", kind: .ssh))</SafePassword>
      </Terminal>
    </Connection>
    <Connection>
      <ConnectionType>WebBrowser</ConnectionType>
      <Name>Wiki</Name>
    </Connection>
  </Connections>
  <DatabaseID>db-123</DatabaseID>
  <Version>2</Version>
</RDMExport>
"""

final class RdmCodecTests: XCTestCase {
    func testRealExportPasswords() {
        // Exports made by the owner in RDM 2026.3 with made-up data (see Orkestro's codec.test.ts).
        XCTAssertEqual(Rdm.decodePassword("v7WH/SIX/6S8qiqbulx/JQ==", kind: .rdp), "Test-RDP-123")
        XCTAssertEqual(Rdm.decodePassword("HoX6S6i1SgRpriAjgjr7bQ==", kind: .ssh), "Test-SSH-456")
        XCTAssertEqual(Rdm.encodePassword("Test-RDP-123", kind: .rdp), "v7WH/SIX/6S8qiqbulx/JQ==")
    }

    func testRoundTripAndGarbage() {
        for p in ["", "a", "12345678", "Пароль №1 🔑", String(repeating: "x", count: 100)] {
            XCTAssertEqual(Rdm.decodePassword(Rdm.encodePassword(p, kind: .rdp), kind: .rdp), p)
            XCTAssertEqual(Rdm.decodePassword(Rdm.encodePassword(p, kind: .ssh), kind: .ssh), p)
        }
        XCTAssertNil(Rdm.decodePassword("not base64 at all!!", kind: .rdp))
        XCTAssertNil(Rdm.decodePassword("AAAA", kind: .rdp))
        XCTAssertNil(Rdm.decodePassword("v7WH/SIX/6S8qiqbulx/JQ==", kind: .ssh))
    }

    func testProtectedFile() throws {
        XCTAssertTrue(Rdm.isProtected(try String(contentsOf: fixture("sample-protected.rdm"), encoding: .utf8)))
        XCTAssertFalse(Rdm.isProtected(try String(contentsOf: fixture("sample-plain.rdm"), encoding: .utf8)))
    }

    func testRealSampleImportAndExport() throws {
        let file = try Rdm.parse(String(contentsOf: fixture("sample-plain.rdm"), encoding: .utf8))
        let r = try Rdm.build(file, into: [], target: nil, localVpns: [], encrypt: sec)
        XCTAssertEqual([r.folders, r.rdp, r.ssh, r.passwordsImported, r.passwordsFailed], [2, 1, 1, 2, 0])
        let rdp = try XCTUnwrap(r.nodes.first { $0.kind == .rdp })
        let ssh = try XCTUnwrap(r.nodes.first { $0.kind == .ssh })
        XCTAssertEqual([rdp.host, rdp.username, rdp.domain], ["10.0.0.1", "testuser", "TEST"])
        XCTAssertEqual([ssh.host, ssh.username], ["10.0.0.2", "root"])
        XCTAssertEqual(rdp.password.map(plain), "Test-RDP-123")
        XCTAssertEqual(ssh.password.map(plain), "Test-SSH-456")

        let (xml, written) = Rdm.export(r.nodes, folders: nil, decrypt: plain)
        XCTAssertEqual(written, 2)
        XCTAssertTrue(xml.contains("<SafePassword>v7WH/SIX/6S8qiqbulx/JQ==</SafePassword>"))
        XCTAssertTrue(xml.contains("<SafePassword>HoX6S6i1SgRpriAjgjr7bQ==</SafePassword>"))
        XCTAssertTrue(xml.contains("<Domain>TEST</Domain>"))
        XCTAssertTrue(xml.contains("<ProxyType>Socks4</ProxyType>")) // kept from the file
        XCTAssertFalse(xml.contains("PasswordHistory"))
        let again = try Rdm.build(Rdm.parse(xml), into: [], target: nil, localVpns: [], encrypt: sec)
        XCTAssertEqual(again.passwordsImported, 2)
    }
}

final class RdmTreeTests: XCTestCase {
    func testParse() throws {
        let f = try Rdm.parse(sample)
        XCTAssertEqual(f.entries.map(\.kind), [.folder, .rdp, .ssh])
        XCTAssertEqual(f.skipped.map(\.name), ["Wiki"])
        let rdp = f.entries[1]
        XCTAssertEqual(rdp.name, "DC01 & co")
        XCTAssertEqual(rdp.host, "10.0.0.5")
        XCTAssertEqual(rdp.port, 3390)
        XCTAssertEqual(rdp.username, "CORP\\admin")
        XCTAssertEqual(f.entries[0].parentPath, ["Office"])
        XCTAssertEqual(f.entries[2].parentPath, ["Office"])
        XCTAssertEqual(f.entries[2].port, 2200)
        XCTAssertEqual(f.folders, [["Office"], ["Office", "Servers"]])
    }

    func testBuildAndMerge() throws {
        let first = try Rdm.build(Rdm.parse(sample), into: [], target: nil, localVpns: [], encrypt: sec)
        XCTAssertEqual([first.folders, first.rdp, first.ssh, first.passwordsImported], [2, 1, 1, 2])
        let office = try XCTUnwrap(first.nodes.first { $0.name == "Office" })
        let servers = try XCTUnwrap(first.nodes.first { $0.name == "Servers" })
        XCTAssertEqual(servers.parentId, office.id)
        let dc = try XCTUnwrap(first.nodes.first { $0.name == "DC01 & co" })
        XCTAssertEqual(dc.parentId, servers.id)
        XCTAssertEqual(dc.password.map(plain), "secret-rdp")

        // The same file again, with a new password and username: updated, not duplicated.
        let changed = sample
            .replacingOccurrences(of: Rdm.encodePassword("secret-rdp", kind: .rdp), with: Rdm.encodePassword("new-pass", kind: .rdp))
            .replacingOccurrences(of: "CORP\\admin", with: "CORP\\boss")
        let again = try Rdm.build(Rdm.parse(changed), into: first.nodes, target: nil, localVpns: [], encrypt: sec)
        XCTAssertEqual([again.folders, again.rdp, again.ssh, again.updated], [0, 0, 0, 2])
        XCTAssertEqual(again.nodes.count, first.nodes.count)
        let dc2 = try XCTUnwrap(again.nodes.first { $0.name == "DC01 & co" })
        XCTAssertEqual(dc2.id, dc.id)
        XCTAssertEqual(dc2.password.map(plain), "new-pass")
        XCTAssertEqual(dc2.username, "CORP\\boss")

        // A different address in the same folder is a new connection.
        let other = try Rdm.build(Rdm.parse(sample.replacingOccurrences(of: "10.0.0.5:3390", with: "10.0.0.6")),
                                  into: first.nodes, target: nil, localVpns: [], encrypt: sec)
        XCTAssertEqual([other.rdp, other.updated], [1, 1])
    }

    func testBrokenPasswordAndTargetFolder() throws {
        let broken = sample.replacingOccurrences(of: Rdm.encodePassword("secret-rdp", kind: .rdp), with: "GARBAGE=")
        let r = try Rdm.build(Rdm.parse(broken), into: [], target: nil, localVpns: [], encrypt: sec)
        XCTAssertEqual([r.passwordsFailed, r.passwordsImported], [1, 1])
        XCTAssertNil(r.nodes.first { $0.kind == .rdp }?.password)

        let target = Node(id: "T", kind: .folder, name: "Clients", parentId: nil, order: 0)
        let t = try Rdm.build(Rdm.parse(sample), into: [target], target: "T", localVpns: [], encrypt: sec)
        XCTAssertEqual(t.nodes.first { $0.name == "Office" }?.parentId, "T")
    }

    func testSelectFolders() throws {
        let f = try Rdm.parse(sample)
        let only = f.selecting([Rdm.key(["Office", "Servers"])])
        let r = try Rdm.build(only, into: [], target: nil, localVpns: [], encrypt: sec)
        XCTAssertNil(r.nodes.first { $0.name == "Servers" }?.parentId)
        XCTAssertEqual(r.nodes.map(\.name).sorted(), ["DC01 & co", "Servers"])
    }

    func testExportRoundTripAndPart() throws {
        let r = try Rdm.build(Rdm.parse(sample), into: [], target: nil, localVpns: [], encrypt: sec)
        var nodes = r.nodes
        var ftp = Node(kind: .ftp, name: "Hosting", parentId: nil, order: 9)
        ftp.host = "ftp.test"
        nodes.append(ftp)
        let (xml, _) = Rdm.export(nodes, folders: nil, decrypt: plain, databaseId: "db-123")
        XCTAssertFalse(xml.contains("Hosting"))
        XCTAssertTrue(xml.contains("OptimizeForRetinaDisplays"))
        XCTAssertTrue(xml.contains("<Name>DC01 &amp; co</Name>"))
        XCTAssertTrue(xml.contains("<Port>2200</Port>"))
        XCTAssertTrue(xml.contains("<DatabaseID>db-123</DatabaseID>"))
        XCTAssertLessThan(xml.range(of: "<Connections>")!.lowerBound, xml.range(of: "<DatabaseID>")!.lowerBound)
        let back = try Rdm.build(Rdm.parse(xml), into: [], target: nil, localVpns: [], encrypt: sec)
        XCTAssertEqual([back.folders, back.rdp, back.ssh, back.ftp], [2, 1, 1, 0])
        let dc = try XCTUnwrap(back.nodes.first { $0.kind == .rdp })
        XCTAssertEqual([dc.host, dc.username], ["10.0.0.5", "CORP\\admin"])
        XCTAssertEqual(dc.port, 3390)
        XCTAssertEqual(dc.password.map(plain), "secret-rdp")
        XCTAssertEqual(back.nodes.first { $0.kind == .ssh }?.password.map(plain), "secret-ssh")

        let servers = try XCTUnwrap(r.nodes.first { $0.name == "Servers" })
        let (part, _) = Rdm.export(r.nodes, folders: [servers.id], decrypt: plain)
        XCTAssertTrue(part.contains("<Name>DC01 &amp; co</Name>"))
        XCTAssertFalse(part.contains("gateway"))
        XCTAssertFalse(part.contains("<Name>Office</Name>"))
        XCTAssertTrue(part.contains("<Group>Servers</Group>"))
        let p = try Rdm.build(Rdm.parse(part), into: [], target: nil, localVpns: [], encrypt: sec)
        XCTAssertEqual([p.folders, p.rdp, p.ssh], [1, 1, 0])
    }
}

final class ShareTests: XCTestCase {
    func tree() -> [Node] {
        var a = Node(id: "A", kind: .folder, name: "Clients", parentId: nil, order: 0)
        a["vpn"] = "Office VPN"
        a["gfx"] = "noh264"
        let b = Node(id: "B", kind: .folder, name: "Acme", parentId: "A", order: 0)
        var r = Node(id: "r", kind: .rdp, name: "DC", parentId: "B", order: 0)
        r.host = "10.0.0.1"; r.port = 3390; r.username = "admin"; r.domain = "ACME"; r.password = sec("rdp-pass")
        r["highDpi"] = "on"; r["scale"] = 150; r["mods"] = .object(["cmd": "win"])
        var s = Node(id: "s", kind: .ssh, name: "gw", parentId: nil, order: 1)
        s.host = "gw.test"; s.username = "root"; s.password = sec("ssh-pass"); s["termTheme"] = "dark"
        var f = Node(id: "f", kind: .ftp, name: "Hosting", parentId: "B", order: 1)
        f.host = "ftp.shop.test"; f.encryption = .implicit; f.port = 990; f.username = "shop"; f.password = sec("ftp-pass")
        f.startDir = "/www"
        return [a, b, r, s, f]
    }

    func testEncryptedWithPassword() throws {
        let text = try Share.encode(Share.entries(tree(), folderIds: nil, decrypt: plain), password: "correct horse")
        XCTAssertTrue(Share.isShareFile(text))
        XCTAssertFalse(Share.isShareFile(sample))
        XCTAssertFalse(text.contains("rdp-pass"))
        XCTAssertFalse(text.contains("10.0.0.1"))
        XCTAssertThrowsError(try Share.decode(text, password: "wrong")) { XCTAssertEqual($0 as? Share.ShareError, .wrongPassword) }
        let file = try Share.decode(text, password: "correct horse")
        XCTAssertEqual(file.entries.map(\.name).sorted(), ["Acme", "Clients", "DC", "Hosting", "gw"])
    }

    func testSettingsAndMerge() throws {
        let file = try Share.decode(Share.encode(Share.entries(tree(), folderIds: nil, decrypt: plain), password: "p"), password: "p")
        let target = Node(id: "T", kind: .folder, name: "From friend", parentId: nil, order: 0)
        let r = try Rdm.build(file, into: [target], target: "T", localVpns: ["Office VPN"], encrypt: sec)
        let clients = try XCTUnwrap(r.nodes.first { $0.name == "Clients" })
        XCTAssertEqual(clients.parentId, "T")
        XCTAssertEqual(clients["vpn"], "Office VPN")
        XCTAssertEqual(clients["gfx"], "noh264")
        let dc = try XCTUnwrap(r.nodes.first { $0.name == "DC" })
        XCTAssertEqual([dc.host, dc.username, dc.domain], ["10.0.0.1", "admin", "ACME"])
        XCTAssertEqual(dc.port, 3390)
        XCTAssertEqual(dc["highDpi"], "on")
        XCTAssertEqual(dc["scale"]?.intValue, 150)
        XCTAssertEqual(dc["mods"], .object(["cmd": "win"]))
        XCTAssertEqual(dc.password.map(plain), "rdp-pass")
        XCTAssertEqual(r.nodes.first { $0.name == "gw" }?["termTheme"], "dark")
        let ftp = try XCTUnwrap(r.nodes.first { $0.name == "Hosting" })
        XCTAssertEqual(ftp.encryption, .implicit)
        XCTAssertEqual(ftp.port, 990)
        XCTAssertEqual(ftp.startDir, "/www")
        XCTAssertEqual(r.passwordsImported, 3)

        var changed = tree()
        changed[2].password = sec("new")
        let file2 = try Share.decode(Share.encode(Share.entries(changed, folderIds: nil, decrypt: plain), password: "p"), password: "p")
        let again = try Rdm.build(file2, into: r.nodes, target: "T", localVpns: [], encrypt: sec)
        XCTAssertEqual([again.folders, again.rdp, again.ssh, again.ftp, again.updated], [0, 0, 0, 0, 3])
        XCTAssertEqual(again.nodes.first { $0.name == "DC" }?.password.map(plain), "new")
    }

    /// The owner's rule (as in the Windows app): an import never changes the VPN of what is
    /// already in the tree; new folders and connections take the file's VPN only when this Mac has
    /// one of that name (written as this Mac names it), otherwise none.
    func testImportKeepsVpnsAndTakesOnlyKnownOnes() throws {
        var clients = Node(id: "C", kind: .folder, name: "Clients", parentId: nil, order: 0)
        clients["vpn"] = "Own VPN"
        var dc = Node(id: "dc", kind: .rdp, name: "DC", parentId: "C", order: 0)
        dc.host = "10.0.0.1"
        dc.vpnMode = .custom
        dc.vpn = "Own VPN"
        let file = ImportFile(entries: [
            ImportedEntry(kind: .folder, parentPath: [], name: "Clients", extra: ["vpn": "Acme VPN"]),
            ImportedEntry(kind: .rdp, parentPath: ["Clients"], name: "DC", host: "10.0.0.1",
                          extra: ["vpnMode": "none"]),
            ImportedEntry(kind: .folder, parentPath: [], name: "Acme", extra: ["vpn": "acme vpn"]),
            ImportedEntry(kind: .folder, parentPath: [], name: "Ромашка", extra: ["vpn": "Romashka VPN"]),
            ImportedEntry(kind: .folder, parentPath: ["Acme"], name: "Lab", extra: ["vpnMode": "none"]),
            ImportedEntry(kind: .rdp, parentPath: ["Acme"], name: "Web", host: "10.0.0.2",
                          extra: ["vpnMode": "custom", "vpn": "ACME VPN"]),
            ImportedEntry(kind: .ssh, parentPath: ["Acme"], name: "Gate", host: "10.0.0.3",
                          extra: ["vpnMode": "custom", "vpn": "Other VPN"]),
            ImportedEntry(kind: .ssh, parentPath: ["Acme"], name: "Box", host: "10.0.0.4",
                          extra: ["vpnMode": "none"])
        ], skipped: [])
        let mac = ["Acme VPN", "Own VPN"]
        let r = try Rdm.build(file, into: [clients, dc], target: nil, localVpns: mac, encrypt: sec)
        func node(_ name: String) throws -> Node { try XCTUnwrap(r.nodes.first { $0.name == name }) }
        // Already here: untouched.
        XCTAssertEqual(try node("Clients").vpn, "Own VPN")
        XCTAssertEqual(try node("DC").vpnMode, .custom)
        XCTAssertEqual(try node("DC").vpn, "Own VPN")
        // New, the Mac has it: as the Mac names it.
        XCTAssertEqual(try node("Acme").vpn, "Acme VPN")
        XCTAssertEqual(try node("Web").vpnMode, .custom)
        XCTAssertEqual(try node("Web").vpn, "Acme VPN")
        // New, the Mac doesn't have it: none (the folder follows the one above, the connection its folder).
        XCTAssertNil(try node("Ромашка").vpn)
        XCTAssertEqual(try node("Gate").vpnMode, .folder)
        XCTAssertNil(try node("Gate").vpn)
        // "No VPN" comes over as it is.
        XCTAssertTrue(try node("Lab").folderWithoutVpn)
        XCTAssertEqual(try node("Box").vpnMode, VpnMode.none)
        XCTAssertEqual(r.missingVpns, ["Other VPN", "Romashka VPN"])
        // The same is known before the import; nothing missing when the Mac has them all.
        XCTAssertEqual(Rdm.missingVpns(file, in: [clients, dc], target: nil, localVpns: mac), ["Other VPN", "Romashka VPN"])
        XCTAssertEqual(Rdm.missingVpns(file, in: [clients, dc], target: nil,
                                       localVpns: mac + ["romashka vpn", "Other VPN"]), [])
        // The file's VPN for "Clients" is not listed: that folder keeps its own.
        XCTAssertFalse(r.missingVpns.contains("Acme VPN"))
    }

    func testPartOfTree() throws {
        let entries = Share.entries(tree(), folderIds: ["B"], decrypt: plain)
        let file = try Share.decode(Share.encode(entries, password: "p"), password: "p")
        XCTAssertEqual(file.entries.map(\.name).sorted(), ["Acme", "DC", "Hosting"])
        XCTAssertEqual(file.entries.first { $0.name == "Acme" }?.parentPath, [])
        XCTAssertEqual(file.entries.first { $0.name == "DC" }?.parentPath, ["Acme"])
    }
}
