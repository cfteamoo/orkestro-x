import Foundation
import XCTest

@testable import OrkestroCore
@testable import OrkestroNet

// Tests for what a hostile file or server must not be able to do: read passwords out of the
// connections file, move a saved password to another address, stop the app with made-up numbers.
// Every name, address and password here is made up.

// Fake vault for the structure tests: "ciphertext" = plain text.
private func sec(_ p: String) -> Secret { Secret(ct: p, iv: "", tag: "") }
private func plain(_ s: Secret) -> String { s.ct }

final class RdmSecretsTests: XCTestCase {
    /// An imported .rdm leaves RDM's own copy of the passwords (and their history) out of the
    /// tree: they are readable by anyone, RDM's key being the same everywhere.
    func testImportKeepsNoRdmPasswords() throws {
        let file = try Rdm.parse(String(contentsOf: fixture("sample-plain.rdm"), encoding: .utf8))
        let r = try Rdm.build(file, into: [], target: nil, encrypt: sec)
        let saved = JSONValue.array(r.nodes.map(\.json)).serialized(pretty: false)
        XCTAssertFalse(saved.contains("SafePassword"))
        XCTAssertFalse(saved.contains("PasswordHistory"))
        XCTAssertFalse(saved.contains("MetaInformation"))
        // The rest of the record stays for an export back, and the passwords are in their place.
        XCTAssertTrue(saved.contains("ProxyType"))
        XCTAssertEqual(r.nodes.first { $0.kind == .rdp }?.password.map(plain), "Test-RDP-123")
        XCTAssertEqual(r.nodes.first { $0.kind == .ssh }?.password.map(plain), "Test-SSH-456")
    }

    func testExportWithoutPasswords() throws {
        let file = try Rdm.parse(String(contentsOf: fixture("sample-plain.rdm"), encoding: .utf8))
        let r = try Rdm.build(file, into: [], target: nil, encrypt: sec)
        let (xml, written) = Rdm.export(r.nodes, folders: nil, passwords: false, decrypt: plain)
        XCTAssertEqual(written, 0)
        XCTAssertFalse(xml.contains("SafePassword"))
        XCTAssertTrue(xml.contains("<UserName>testuser</UserName>"))
        XCTAssertTrue(xml.contains("<ProxyType>Socks4</ProxyType>"))
    }

    func testScrubDropsSecretsAndKeepsSwitches() {
        let rdm: [String: JSONValue] = [
            "Name": "x",
            "RDP": .object([
                "UserName": "u", "SafePassword": "c2VjcmV0", "PromptForPassword": "true",
                "PasswordItem": .object(["SafeSensitiveData": "zzz"])
            ]),
            "Terminal": .object(["Host": "h", "PrivateKeyPassPhraseItem": .object(["x": "y"]), "SafePrivateKeyData": "k"]),
            "MetaInformation": .object(["PasswordHistory": .array(["a"])]),
            "Sub": .array([.object(["SafePassword": "q", "Keep": 1])])
        ]
        let c = Rdm.scrubbed(rdm)
        XCTAssertEqual(c["Name"], "x")
        XCTAssertNil(c["MetaInformation"])
        XCTAssertEqual(c["RDP"], .object(["UserName": "u", "PromptForPassword": "true"]))
        XCTAssertEqual(c["Terminal"], .object(["Host": "h"]))
        XCTAssertEqual(c["Sub"], .array([.object(["Keep": 1])]))
        // Clean already: nothing to do.
        var nodes = [Node(kind: .rdp, name: "n", parentId: nil, order: 0)]
        nodes[0].raw["foreign"] = .object(["rdm": .object(c), "Color": "red"])
        XCTAssertFalse(Rdm.scrubForeign(&nodes))
        nodes[0].raw["foreign"] = .object(["rdm": .object(rdm), "Color": "red"])
        XCTAssertTrue(Rdm.scrubForeign(&nodes))
        XCTAssertEqual(nodes[0].raw["foreign"], .object(["rdm": .object(c), "Color": "red"]))
    }

    /// A file written before 0.41 has the passwords in it; opening it takes them out of the file
    /// and of the backups made of it. Everything else stays, and the backups still open.
    func testOpenRemovesRdmPasswordsFromFileAndBackups() throws {
        let dir = tempDir()
        let paths = VaultPaths(documents: dir.appendingPathComponent("d"), support: dir.appendingPathComponent("s"))
        let store = VaultStore(paths: paths)
        try store.open()
        var n = Node(kind: .rdp, name: "old import", parentId: nil, order: 0)
        n.password = try store.encrypt("kept")
        n.raw["foreign"] = .object(["rdm": .object([
            "Name": "old import",
            "RDP": .object(["UserName": "u", "SafePassword": "c2VjcmV0"]),
            "MetaInformation": .object(["PasswordHistory": "x"])
        ])])
        try store.save(nodes: [n])
        let backup = try store.backup(label: "manual")
        XCTAssertTrue(try String(contentsOf: paths.vault, encoding: .utf8).contains("SafePassword"))
        XCTAssertTrue(try String(contentsOf: backup, encoding: .utf8).contains("SafePassword"))

        let again = VaultStore(paths: paths)
        XCTAssertEqual(try again.open(), .unlocked)
        for url in [paths.vault, backup] {
            let text = try String(contentsOf: url, encoding: .utf8)
            XCTAssertFalse(text.contains("SafePassword"), url.lastPathComponent)
            XCTAssertFalse(text.contains("MetaInformation"), url.lastPathComponent)
            XCTAssertTrue(text.contains("UserName"), url.lastPathComponent)
        }
        XCTAssertEqual(try again.decrypt(again.nodes[0].password!), "kept")
        XCTAssertEqual(again.listBackups(checkAccess: true).first?.access, .key)
        XCTAssertEqual(try again.restoreBackup(backup.lastPathComponent), .unlocked)
        XCTAssertEqual(try again.decrypt(again.nodes[0].password!), "kept")
    }
}

final class BackupRestoreTests: XCTestCase {
    /// A backup of a file without a password (before 0.61) whose key is not on this Mac is
    /// refused before anything is replaced (restoring it used to replace the file first and
    /// fail after).
    func testRestoreRefusesBackupWithAnotherKey() throws {
        let dir = tempDir()
        let paths = VaultPaths(documents: dir.appendingPathComponent("d"), support: dir.appendingPathComponent("s"))
        let store = VaultStore(paths: paths)
        try store.open()
        var n = Node(kind: .ssh, name: "s", parentId: nil, order: 0)
        n.password = try store.encrypt("pw")
        try store.save(nodes: [n])
        func access(_ name: String) -> BackupInfo.Access? { store.listBackups(checkAccess: true).first { $0.name == name }?.access }

        // Another Mac's backup of an old file, put into the backup folder: its key is not here.
        let otherKey = VaultCrypto.newKey()
        let old = VaultFile(kdf: nil, sentinel: try VaultCrypto.makeSentinel(key: otherKey), nodes: [], settings: Settings(), trust: nil)
        let foreign = paths.backupDir.appendingPathComponent("Connections-2026-02-02T00-00-00-000Z-manual.orkestro")
        try writeAtomic(old.serialized(), to: foreign)
        XCTAssertEqual(access(foreign.lastPathComponent), .otherKey)
        let before = try Data(contentsOf: paths.vault)
        XCTAssertThrowsError(try store.restoreBackup(foreign.lastPathComponent)) { XCTAssertEqual($0 as? VaultError, .backupOtherKey) }
        XCTAssertEqual(try Data(contentsOf: paths.vault), before)
        XCTAssertEqual(try store.decrypt(store.nodes[0].password!), "pw")
        XCTAssertFalse(store.listBackups().contains { $0.kind == .restore })

        // A backup with the user's own password restores; without this Mac's copy of the key
        // it is locked until the password.
        try store.enableMasterPassword("master pass 1")
        let now = try store.backup(label: "manual").lastPathComponent
        XCTAssertEqual(access(now), .key)
        try FileManager.default.removeItem(at: paths.rememberedFile)
        XCTAssertEqual(try store.restoreBackup(now), .locked)
        XCTAssertEqual(access(now), .master)
        try store.unlock(password: "master pass 1")
        XCTAssertEqual(try store.decrypt(store.nodes[0].password!), "pw")

        // A damaged file is told apart and refused as well.
        let broken = paths.backupDir.appendingPathComponent("Connections-2026-01-01T00-00-00-000Z-manual.orkestro")
        try Data("not json".utf8).write(to: broken)
        XCTAssertEqual(access(broken.lastPathComponent), .damaged)
        XCTAssertThrowsError(try store.restoreBackup(broken.lastPathComponent))
    }
}

final class ShareSafetyTests: XCTestCase {
    /// A shared file names an existing connection (same name and address) and tries, through its
    /// free-form settings, to move it to another address, switch its server check off and plant
    /// fields of its own. The saved password would have gone to the new address.
    func testFileCannotMoveAConnectionOrPlantFields() throws {
        var db = Node(id: "db", kind: .ssh, name: "prod-db", parentId: nil, order: 0)
        db.host = "10.0.0.9"
        db.username = "root"
        db.password = sec("saved")
        let entry: JSONValue = .object([
            "kind": "ssh", "path": .array([]), "name": "prod-db", "host": "10.0.0.9", "port": 22, "username": "root",
            "extra": .object([
                "host": "attacker.example.test", "port": 2222, "username": "evil", "id": "zzz", "parentId": "nowhere",
                "password": .object(["ct": "x", "iv": "", "tag": ""]),
                "hostKeyCheck": "off", "termTheme": "dark", "vpn": "Office VPN", "unknownField": 1
            ])
        ])
        let file = try Share.decode(Share.encode([entry], password: "p-123456"), password: "p-123456")
        let r = try Rdm.build(file, into: [db], target: nil, encrypt: sec)
        XCTAssertEqual(r.updated, 1)
        XCTAssertEqual(r.nodes.count, 1)
        let n = try XCTUnwrap(r.nodes.first)
        XCTAssertEqual([n.id, n.host, n.username], ["db", "10.0.0.9", "root"])
        XCTAssertEqual(n.port, 22)
        XCTAssertNil(n.parentId)
        XCTAssertEqual(n.password.map(plain), "saved")
        XCTAssertNil(n.raw["hostKeyCheck"])
        XCTAssertNil(n.raw["unknownField"])
        // Ordinary settings still come along.
        XCTAssertEqual(n["termTheme"], "dark")
        XCTAssertEqual(n["vpn"], "Office VPN")
    }

    func testSettingsOfTheWrongKindAreDropped() {
        let rdp = Share.cleanExtra([
            "gfx": "bogus", "zoom": 100000, "nla": "off", "certCheck": "off", "highDpi": 1, "console": "yes",
            "perf": .object(["font": "on", "evil": "on", "comp": 5]),
            "mods": .object(["cmd": "win", "alt": "nuke"]),
            "termTheme": "dark", "startDir": "/www", "host": "attacker.example.test"
        ], kind: .rdp)
        let wantRdp: [String: JSONValue] = ["nla": "off", "perf": .object(["font": "on"]), "mods": .object(["cmd": "win"])]
        XCTAssertEqual(rdp, wantRdp)

        let ftp = Share.cleanExtra(["certCheck": "on", "hostKeyCheck": "off", "encryption": "implicit", "startDir": "/www\nDELE x"], kind: .ftp)
        let wantFtp: [String: JSONValue] = ["certCheck": "on", "encryption": "implicit"]
        XCTAssertEqual(ftp, wantFtp)

        let folder = Share.cleanExtra(["vpn": "Office VPN", "gfx": "default", "collapsed": true, "nla": "off"], kind: .folder)
        let wantFolder: [String: JSONValue] = ["vpn": "Office VPN", "gfx": "default"]
        XCTAssertEqual(folder, wantFolder)
    }

    /// Key-derivation numbers made up to overflow in the C code: "not a shared file", no crash,
    /// and nothing is computed before the check.
    func testMadeUpKeyParametersAreRefused() throws {
        let good = try Share.encode([], password: "p-123456")
        let base = try XCTUnwrap(try JSONValue.parse(good).objectValue)
        let changes: [(String, JSONValue)] = [
            ("memoryCost", -1), ("memoryCost", 1e12), ("memoryCost", 16), ("timeCost", -5), ("timeCost", 4_000_000_000),
            ("parallelism", 0), ("parallelism", 1e9), ("salt", ""), ("salt", "AA==")
        ]
        for (key, value) in changes {
            var o = base
            var kdf = o["kdf"]?.objectValue ?? [:]
            kdf[key] = value
            o["kdf"] = .object(kdf)
            XCTAssertThrowsError(try Share.decode(JSONValue.object(o).serialized(), password: "p-123456"), "\(key)") {
                XCTAssertEqual($0 as? Share.ShareError, .notShareFile)
            }
        }
        XCTAssertEqual(try Share.decode(good, password: "p-123456").entries.count, 0)
    }
}

final class DamagedNumbersTests: XCTestCase {
    func testKeyParameters() {
        let salt = VaultCrypto.randomBytes(16).base64EncodedString()
        XCTAssertTrue(VaultCrypto.KdfParams.new().isValid)
        let bad = [
            VaultCrypto.KdfParams(memoryCost: -1, timeCost: 2, parallelism: 1, salt: salt),
            VaultCrypto.KdfParams(memoryCost: Int.max, timeCost: 2, parallelism: 1, salt: salt),
            VaultCrypto.KdfParams(memoryCost: 19456, timeCost: -1, parallelism: 1, salt: salt),
            VaultCrypto.KdfParams(memoryCost: 19456, timeCost: 2, parallelism: 0, salt: salt),
            VaultCrypto.KdfParams(memoryCost: 19456, timeCost: 2, parallelism: 1, salt: "not base64 !")
        ]
        for p in bad {
            XCTAssertFalse(p.isValid)
            XCTAssertThrowsError(try VaultCrypto.deriveKey(password: "x", params: p))
        }
    }

    func testVaultFileNumbers() throws {
        let head = #"{"app":"orkestro","sentinel":{"ct":"a","iv":"b","tag":"c"},"#
        for schema in ["1e300", "-1e300", "1.5", "-3"] {
            XCTAssertThrowsError(try VaultFile.parse(Data((head + "\"schema\":\(schema)}").utf8)), schema)
        }
        let text = head + #""schema":2,"nodes":["#
            + #"{"id":"1","kind":"ssh","name":"a","parentId":null,"order":1e300},"#
            + #"{"id":"2","kind":"ssh","name":"b","parentId":null,"order":4e9},"#
            + #"{"id":"3","kind":"ssh","name":"c","parentId":null,"order":-4e9},"#
            + #"{"id":"4","kind":"ssh","name":"d","parentId":null,"order":2.7}],"#
            + #""settings":{"backupKeep":1e300,"sshFontSize":9e18}}"#
        let f = try VaultFile.parse(Data(text.utf8))
        XCTAssertEqual(f.nodes.map(\.order), [0, 1_000_000_000, -1_000_000_000, 2])
        XCTAssertEqual(Tree.nextOrder(f.nodes, parentId: nil), 1_000_000_001)
        XCTAssertEqual(f.settings.int("backupKeep"), 7)
        XCTAssertEqual(f.settings.int("sshFontSize"), 2_000_000_000)
        _ = f.serialized()
    }

    func testSums() {
        XCTAssertEqual(Int64.max.addingClamped(5), Int64.max)
        XCTAssertEqual(Int64.min.addingClamped(-5), Int64.min)
        XCTAssertEqual(Int64(40).addingClamped(2), 42)
        XCTAssertNil(Double.nan.safeInt)
        XCTAssertNil(Double.infinity.safeInt)
        XCTAssertNil(1e300.safeInt)
        XCTAssertEqual((-2.9).safeInt, -2)
    }

    /// Sizes are the server's word: a folder of files with made-up sizes is still downloaded.
    func testTransferOfFilesWithMadeUpSizes() throws {
        final class Liar: FileBackend, @unchecked Sendable {
            var onLost: (@Sendable (String?) -> Void)?
            func home() throws -> String { "/" }
            func list(_ path: String) throws -> [RemoteEntry] {
                [RemoteEntry(name: "a", kind: .file, size: Int64.max), RemoteEntry(name: "b", kind: .file, size: Int64.max),
                 RemoteEntry(name: "c", kind: .file, size: -7)]
            }
            func stat(_ path: String) throws -> RemoteKind? { path == "/d" ? .dir : .file }
            func mkdir(_ path: String) throws {}
            func rename(_ from: String, to: String) throws {}
            func remove(_ path: String, isDir: Bool) throws {}
            func chmod(_ path: String, mode: UInt) throws {}
            func download(_ remote: String, to local: URL, cancel: CancelFlag, onBytes: @escaping @Sendable (Int64) -> Void) throws {
                try Data("x".utf8).write(to: local)
                onBytes(Int64.max)
            }
            func upload(_ local: URL, to remote: String, cancel: CancelFlag, onBytes: @escaping @Sendable (Int64) -> Void) throws {}
            func close() {}
        }
        let events = Events()
        let engine = FilesEngine(backend: Liar(), tmpRoot: tempDir("tmp"), parallel: { 1 }, onEvent: events.add)
        let dest = tempDir("dest")
        let ids = engine.download([("/d", RemoteEntry(name: "d", kind: .dir))], to: dest)
        events.wait(ids)
        let e = try XCTUnwrap(events.last(ids[0]))
        XCTAssertEqual(e.state, .done)
        XCTAssertEqual(e.total, Int64.max)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dest.appendingPathComponent("d/c").path))
        engine.close()
    }
}

final class CertificateTests: XCTestCase {
    // Made with openssl for these tests (keys thrown away). "Example Org" certificate for
    // files.example.test with alternative names; a Windows-like one with only a common name;
    // one issued by "Example Test CA".
    let san = Data(base64Encoded: "MIIDYDCCAkigAwIBAgIUBhWGeLxwNXAk4Ok2NY9wSLYA/p4wDQYJKoZIhvcNAQELBQAwMzEUMBIGA1UECgwLRXhhbXBsZSBPcmcxGzAZBgNVBAMMEmZpbGVzLmV4YW1wbGUudGVzdDAeFw0yNjEyMDUwOTQ4NDVaFw0zNjEyMDIwOTQ4NDVaMDMxFDASBgNVBAoMC0V4YW1wbGUgT3JnMRswGQYDVQQDDBJmaWxlcy5leGFtcGxlLnRlc3QwggEiMA0GCSqGSIb3DQEBAQUAA4IBDwAwggEKAoIBAQCWxRP4Cm0/ZUjo/AgBvnN+VdnGbMdk8iBA57BbR+bcvyfCale+Iri2HQ8oFEFE9l5fadCla+ktne+zhtcxo66RTTTFF28OQlabLnaBMcKhVLUjep+hO0L0D5tRW/Gg8eb9nAexpo7SFMP7zhwnEBZ0F9x0M0/SyKd61sIYC5piNsR426+tvq8cNKXnuUqewCfWsVfuW9WZV/TU/fUNdEyySMAU5DddmO5x88+Izud2ttVvMFvEUBBCKxjgQJobJ3Ae5n1q20C+vAOkVzq9FHzkaTSTmKhGOfukVU99EdAqYeJ0lA5VQ2oA09PGvIszWxtNtbVhgoDbu3ufaz5k+Z3FAgMBAAGjbDBqMEkGA1UdEQRCMECCEmZpbGVzLmV4YW1wbGUudGVzdIISKi5sYWIuZXhhbXBsZS50ZXN0hwTAAAIKhxAgAQ24AAAAAAAAAAAAAAAFMB0GA1UdDgQWBBTbmSb2R2B99tfvCTTzioE79BDShzANBgkqhkiG9w0BAQsFAAOCAQEAMOdaqVEtjk3iuAGLV5BTUXgcfNLWi05t2wXm2qWp9AbcaJxhpQV7k3/05ICERki2Bsu+svw4z2CucC6jfhAoQ4H4WNILl9GHKzvuhepMB4PmBJYzJMfqS3B7vBP20OopIPgIBDi1j0LMMsiF7FgvGfozromKXV7O96owQisdxMJvuldbxSE3cddAmqrKJMAIjUja95QZs3c4aiFOGsyXEu9H/TFOwKdRlW9o3Lh+qsK6N2X9nev0Twg4hnFz+Hg16f+MHYg3Lfctlo2s8UzkbQRcSsfKXZo2qDhgReV/TU7sGEq1OwWY/gFMYVkLdKith9245YSYQEbEg5oDzyDCwA==")!
    let cn = Data(base64Encoded: "MIIBlDCCATmgAwIBAgIUNiy3rqWGpPpFBI9DzHUtACDSNlMwCgYIKoZIzj0EAwIwIjEgMB4GA1UEAwwXU1JWMDEuY29ycC5leGFtcGxlLnRlc3QwHhcNMjYxMjA1MDk0ODQ1WhcNMzYxMjAyMDk0ODQ1WjAiMSAwHgYDVQQDDBdTUlYwMS5jb3JwLmV4YW1wbGUudGVzdDBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABP+hfLxgfSWjw6mUC72y1d5YBz44Il87JoqOwa3Or3uBWrrcgVvSUp+zokQkRhd2DOTuqPFMZfb1VbblwtYul5ejTTBLMB0GA1UdDgQWBBTxsKranzp1NNigbpa07PcYlZNlnjAfBgNVHSMEGDAWgBTxsKranzp1NNigbpa07PcYlZNlnjAJBgNVHRMEAjAAMAoGCCqGSM49BAMCA0kAMEYCIQDOuNIEyIJBANy/L9PFIUmDSz5ez59yMU/cRxVq+qupFwIhAJ5yETTJPuwzoyAkJtbpsJvTjkmJXg8W04d4pPRHd4JV")!
    let leaf = Data(base64Encoded: "MIIBRTCB7AIUGAht93Mx7MnxAakqv9y4W7hjxbEwCgYIKoZIzj0EAwIwLzETMBEGA1UECgwKRXhhbXBsZSBDQTEYMBYGA1UEAwwPRXhhbXBsZSBUZXN0IENBMB4XDTI2MTIwNTA5NDg0NVoXDTM2MTIwMjA5NDg0NVowHDEaMBgGA1UEAwwRbGVhZi5leGFtcGxlLnRlc3QwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAAQ2P3LhHF1ZRNeCPX438AiEKFDPL739x6lUzzG7vCbfL2zyRVrFjZj++X+PCymXl80/ZbFp1w22sXAgTgvlAbp4MAoGCCqGSM49BAMCA0gAMEUCIQCdIZBtsSfUlkoiKOA/c5rFU+ka6fGnf/y8Gw6tnc1NeQIgNZ3y4E7UItgsfnbhGLUDr7IzIRhgYvxcJK4OsKPircw=")!

    func testNamesIssuerAndPin() throws {
        let a = try XCTUnwrap(X509Info(der: san))
        XCTAssertEqual(a.subjectName, "files.example.test")
        XCTAssertEqual(a.issuerName, "files.example.test")
        XCTAssertTrue(a.selfIssued)
        XCTAssertEqual(a.dnsNames, ["files.example.test", "*.lab.example.test"])
        XCTAssertEqual(a.ipAddresses.count, 2)
        // openssl x509 -pubkey | openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | base64
        XCTAssertEqual(a.publicKeyPin, "pB85IEFS7fhoNeUbs9OydXaMFhPDJLSQ5guiTFKk9ds=")

        let b = try XCTUnwrap(X509Info(der: cn))
        XCTAssertEqual(b.subjectName, "SRV01.corp.example.test")
        XCTAssertTrue(b.selfIssued)
        XCTAssertEqual(b.dnsNames, [])
        XCTAssertEqual(b.publicKeyPin, "3s3wL8xlBCzszIL/9sccBKxEMl4psxAsD+5gYyXyyDM=")

        let c = try XCTUnwrap(X509Info(der: leaf))
        XCTAssertEqual(c.subjectName, "leaf.example.test")
        XCTAssertEqual(c.issuerName, "Example Test CA")
        XCTAssertFalse(c.selfIssued)
        XCTAssertEqual(c.publicKeyPin, "zJct5ZPNyShqP3oeZHlpMzzPAgl1YPp1qQOEfBFEqL0=")
    }

    func testAddressMatching() throws {
        let a = try XCTUnwrap(X509Info(der: san))
        XCTAssertTrue(a.matches(host: "files.example.test"))
        XCTAssertTrue(a.matches(host: "FILES.example.test."))
        XCTAssertTrue(a.matches(host: "web1.lab.example.test"))
        XCTAssertFalse(a.matches(host: "a.b.lab.example.test"))
        XCTAssertFalse(a.matches(host: "lab.example.test"))
        XCTAssertFalse(a.matches(host: "other.example.test"))
        XCTAssertTrue(a.matches(host: "192.0.2.10"))
        XCTAssertFalse(a.matches(host: "192.0.2.11"))
        XCTAssertTrue(a.matches(host: "2001:db8::5"))
        XCTAssertTrue(a.matches(host: "[2001:DB8:0:0:0:0:0:5]"))
        XCTAssertFalse(a.matches(host: ""))
        // No alternative names: the common name counts, an IP address never does.
        let b = try XCTUnwrap(X509Info(der: cn))
        XCTAssertTrue(b.matches(host: "srv01.corp.example.test"))
        XCTAssertFalse(b.matches(host: "10.0.0.5"))
    }

    /// Cut or garbled data ends the reading: nil, never a crash.
    func testDamagedCertificates() {
        XCTAssertNil(X509Info(der: Data()))
        XCTAssertNil(X509Info(der: Data([0x30, 0x84, 0xFF, 0xFF, 0xFF, 0xFF])))
        XCTAssertNil(X509Info(der: Data(repeating: 0x30, count: 64)))
        for cut in stride(from: 0, to: san.count, by: 7) {
            _ = X509Info(der: san.prefix(cut))
        }
        var garbled = [UInt8](san)
        for i in stride(from: 3, to: garbled.count, by: 11) {
            let saved = garbled[i]
            garbled[i] = 0xFF
            _ = X509Info(der: Data(garbled))
            garbled[i] = saved
        }
    }
}

final class PlainWordsTests: XCTestCase {
    func testRdpErrors() {
        func key(_ s: String) -> ErrorExplain.Key? { ErrorExplain.key(s) }
        XCTAssertEqual(key("ERRCONNECT_LOGON_FAILURE (ERRCONNECT_LOGON_FAILURE, 0x00020014)"), .auth)
        XCTAssertEqual(key("authentication failed (ERRCONNECT_AUTHENTICATION_FAILED, 0x00020009)"), .auth)
        // The more specific one wins: a locked account is also a failed login.
        XCTAssertEqual(key("ERRCONNECT_ACCOUNT_LOCKED_OUT [ERRCONNECT_LOGON_FAILURE]"), .locked)
        XCTAssertEqual(key("x (ERRCONNECT_PASSWORD_EXPIRED, 0x0002000E)"), .expired)
        XCTAssertEqual(key("x (ERRCONNECT_PASSWORD_MUST_CHANGE, 0x00020013)"), .expired)
        XCTAssertEqual(key("x (ERRCONNECT_ACCOUNT_DISABLED, 0x00020012)"), .disabled)
        XCTAssertEqual(key("x (ERRCONNECT_LOGON_TYPE_NOT_GRANTED, 0x00020018)"), .noRight)
        XCTAssertEqual(key("x (ERRCONNECT_DNS_NAME_NOT_FOUND, 0x00020005)"), .dns)
        XCTAssertEqual(key("x (ERRCONNECT_CONNECT_FAILED, 0x00020006)"), .timeout)
        XCTAssertEqual(key("x (ERRCONNECT_SECURITY_NEGO_CONNECT_FAILED, 0x0002000C)"), .nla)
        XCTAssertEqual(key("x (ERRCONNECT_TLS_CONNECT_FAILED, 0x00020008)"), .tls)
        XCTAssertEqual(key("x (ERRINFO_DISCONNECTED_BY_OTHER_CONNECTION, 0x00010005)"), .otherSession)
        // The first line decides before the rest (a log may mention anything).
        XCTAssertEqual(key("x (ERRCONNECT_DNS_NAME_NOT_FOUND, 0x00020005)\nlog: LOGON_FAILURE earlier"), .dns)
        XCTAssertNil(key("something nobody has seen"))
        XCTAssertNil(ErrorExplain.key(nil))
        XCTAssertEqual(ErrorExplain.text("x (ERRCONNECT_WRONG_PASSWORD, 0x00020015)"), L.t("errors.auth"))
        // Every key has its text in both languages.
        for k in ErrorExplain.Key.allCases {
            XCTAssertNotNil(L.en["errors.\(k.rawValue)"], k.rawValue)
            XCTAssertNotNil(L.ru["errors.\(k.rawValue)"], k.rawValue)
        }
    }

    func testConnectionStatsLine() {
        func node(_ kind: NodeKind, _ enc: FtpEncryption? = nil) -> Node {
            var n = Node(kind: kind, name: "n", parentId: nil, order: 0)
            if let enc { n.encryption = enc }
            return n
        }
        let folder = node(.folder)
        XCTAssertEqual(L.connectionStats([]), L.t("home.noConnections"))
        XCTAssertEqual(L.connectionStats([folder, folder]), L.t("home.noConnections"))
        XCTAssertEqual(L.connectionStats([folder, node(.ssh)]), "1 connection  ·  SSH 1")
        let all = [folder, node(.rdp), node(.rdp), node(.ssh), node(.ftp, .sftp), node(.ftp, .explicit), node(.ftp, FtpEncryption.none), node(.ftp, .implicit)]
        XCTAssertEqual(ConnectionStats(all), ConnectionStats([node(.rdp), node(.rdp), node(.ssh), node(.ftp, .sftp), node(.ftp), node(.ftp), node(.ftp)]))
        XCTAssertEqual(L.connectionStats(all), "7 connections  ·  RDP 2  ·  SSH 1  ·  SFTP 1  ·  FTP 3")
        XCTAssertEqual(L.connectionStats([node(.rdp), node(.ftp, .sftp)]), "2 connections  ·  RDP 1  ·  SFTP 1")
    }

    func testControlCharactersInNames() {
        XCTAssertFalse(RemotePath.hasControlCharacters("/var/www/site (copy) 'x' $HOME"))
        XCTAssertFalse(RemotePath.hasControlCharacters("/папка/файл"))
        XCTAssertTrue(RemotePath.hasControlCharacters("/tmp/a\nrm -rf x"))
        XCTAssertTrue(RemotePath.hasControlCharacters("/tmp/a\u{03}whoami"))
        XCTAssertTrue(RemotePath.hasControlCharacters("/tmp/a\u{1B}[2J"))
        XCTAssertTrue(RemotePath.hasControlCharacters("/tmp/a\u{7F}"))
        XCTAssertTrue(RemotePath.hasControlCharacters("a\rb"))
        XCTAssertFalse(RemoteFiles.validName("a\nb"))
        XCTAssertTrue(RemoteFiles.validName("a b.txt"))
    }
}
