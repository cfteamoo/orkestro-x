import Foundation
import XCTest

@testable import OrkestroCore
@testable import OrkestroNet

func fixture(_ name: String) -> URL {
    Bundle.module.resourceURL!.appendingPathComponent("Fixtures/\(name)")
}

func tempDir() -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("orkx-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

final class JSONTests: XCTestCase {
    func testRoundTripKeepsTypes() throws {
        let text = #"{"a":true,"b":1,"c":1.5,"d":"x\n\"y\" ü 😀","e":null,"f":[false,0,{"g":[]}],"h":{}}"#
        let v = try JSONValue.parse(text)
        XCTAssertEqual(v["a"], .bool(true))
        XCTAssertEqual(v["b"], .number(1))
        XCTAssertEqual(v["b"]?.intValue, 1)
        XCTAssertEqual(v["c"]?.intValue, nil)
        XCTAssertEqual(v["d"]?.stringValue, "x\n\"y\" ü 😀")
        XCTAssertEqual(v["e"], .null)
        XCTAssertEqual(try JSONValue.parse(v.serialized()), v)
        XCTAssertEqual(try JSONValue.parse(v.serialized(pretty: false)), v)
    }

    func testEscapesAndSurrogates() throws {
        XCTAssertEqual(try JSONValue.parse(#""ü😀\/""#), .string("ü😀/"))
        XCTAssertThrowsError(try JSONValue.parse("{\"a\":}"))
        XCTAssertThrowsError(try JSONValue.parse("[1,]"))
        XCTAssertThrowsError(try JSONValue.parse("01x"))
        XCTAssertEqual(try JSONValue.parse("-1.5e3"), .number(-1500))
    }
}

final class CryptoTests: XCTestCase {
    func testEncryptDecrypt() throws {
        let key = VaultCrypto.newKey()
        let s = try VaultCrypto.encrypt("пароль 🔑", key: key)
        XCTAssertEqual(try VaultCrypto.decrypt(s, key: key), "пароль 🔑")
        XCTAssertThrowsError(try VaultCrypto.decrypt(s, key: VaultCrypto.newKey()))
        XCTAssertTrue(VaultCrypto.checkKey(try VaultCrypto.makeSentinel(key: key), key: key))
    }

    /// The master-password key matches what Orkestro (@node-rs/argon2) derived.
    func testArgon2MatchesOrkestro() throws {
        let file = try VaultFile.parse(Data(contentsOf: fixture("master-vault.orkestro")))
        let expected = try String(contentsOf: fixture("master-vault.expected-key"), encoding: .utf8)
        let key = try VaultCrypto.deriveKey(password: "test-master ключ", params: file.kdf!)
        XCTAssertEqual(key.base64EncodedString(), expected.trimmingCharacters(in: .whitespacesAndNewlines))
        XCTAssertTrue(VaultCrypto.checkKey(file.sentinel, key: key))
    }
}

final class VaultFileTests: XCTestCase {
    func testParsesOrkestroFileAndKeepsUnknownFields() throws {
        let file = try VaultFile.parse(Data(contentsOf: fixture("key-vault.orkestro")))
        XCTAssertNil(file.kdf)
        XCTAssertEqual(file.nodes.count, 4)
        let rdp = file.nodes.first { $0.id == "r1" }!
        XCTAssertEqual(rdp.kind, .rdp)
        XCTAssertEqual(rdp.host, "10.0.0.5")
        XCTAssertEqual(rdp.domain, "ACME")
        XCTAssertEqual(rdp.option("gfx"), "noh264")
        XCTAssertEqual(rdp.raw["foreign"]?["Color"], .string("red"))
        let ssh = file.nodes.first { $0.id == "s1" }!
        XCTAssertEqual(ssh.port, 2222)
        XCTAssertNil(ssh.password)
        XCTAssertEqual(ssh.raw["futureField"], .array([1, true, "x"]))
        // Settings: saved over defaults, nested maps merged.
        XCTAssertEqual(file.settings.language, .ru)
        XCTAssertEqual(file.settings.mod(.cmd), .win)
        XCTAssertEqual(file.settings.mod(.ctrl), .ctrl)
        XCTAssertTrue(file.settings.sortManual)
        XCTAssertEqual(file.settings.int("someNewSetting"), 42)
        XCTAssertEqual(file.settings.int("backupKeep"), 7)
        // Written back and read again: nothing lost.
        let again = try VaultFile.parse(file.serialized())
        XCTAssertEqual(again, file)
    }

    func testRejectsOtherFiles() {
        XCTAssertThrowsError(try VaultFile.parse(Data("nope".utf8))) { XCTAssertEqual($0 as? VaultFormatError, .damagedJson) }
        XCTAssertThrowsError(try VaultFile.parse(Data(#"{"app":"x","schema":1}"#.utf8))) {
            XCTAssertEqual($0 as? VaultFormatError, .notOrkestro)
        }
        XCTAssertThrowsError(try VaultFile.parse(Data(#"{"app":"orkestro","schema":9,"sentinel":{"ct":"","iv":"","tag":""}}"#.utf8))) {
            XCTAssertEqual($0 as? VaultFormatError, .newerSchema(9))
        }
    }

    func testMigrations() throws {
        let text = """
            {"app":"orkestro","schema":1,"sentinel":{"ct":"a","iv":"b","tag":"c"},
             "settings":{"rdpScale":150,"rdpHighDpi":true,"density":"regular","sshCmdKey":"ctrl",
                         "toolbar":["new-rdp"],"toolbarVersion":1},
             "nodes":[{"id":"1","kind":"rdp","name":"a","parentId":null,"order":0,"scale":200,"highDpi":"on"},
                      {"id":"2","kind":"ssh","name":"b","parentId":null,"order":1,"cmdKey":"on"}]}
            """
        let f = try VaultFile.parse(Data(text.utf8))
        XCTAssertEqual(f.settings.int("rdpZoom"), 75)
        XCTAssertEqual(f.settings.int("listRowHeight"), 28)
        XCTAssertNil(f.settings.raw["sshCmdKey"])
        XCTAssertEqual(f.settings.toolbar, ["new-rdp", "properties", "copy-user", "copy-pass", "collapse"])
        XCTAssertEqual(f.nodes[0].raw["zoom"]?.intValue, 100)
        XCTAssertNil(f.nodes[0].raw["scale"])
        XCTAssertNil(f.nodes[1].raw["cmdKey"])
    }
}

final class TreeTests: XCTestCase {
    func testPlainName() {
        XCTAssertEqual(Tree.plainName("Ромашка (AB-3, 11)"), "Ромашка")
        XCTAssertEqual(Tree.plainName("Василёк, Лютик( AB-2, 11)"), "Василёк, Лютик")
        XCTAssertEqual(Tree.plainName("Ромашка ОФИС"), "Ромашка ОФИС")
        XCTAssertEqual(Tree.plainName("(AB-1)"), "(AB-1)")
        XCTAssertEqual(Tree.plainName("A (x) b"), "A (x) b")
    }

    func node(_ id: String, _ kind: NodeKind, _ name: String, _ parent: String?, _ order: Int) -> Node {
        Node(id: id, kind: kind, name: name, parentId: parent, order: order)
    }

    func testSortAndMove() {
        var nodes = [
            node("a", .ssh, "srv10", nil, 0), node("b", .ssh, "srv2", nil, 1), node("f", .folder, "Zeta", nil, 2),
            node("c", .rdp, "inner", "f", 0)
        ]
        XCTAssertEqual(Tree.children(nodes, of: nil, manual: false).map(\.id), ["f", "b", "a"])
        XCTAssertEqual(Tree.children(nodes, of: nil, manual: true).map(\.id), ["a", "b", "f"])
        nodes = Tree.move(nodes, id: "a", to: "f", before: "c")
        XCTAssertEqual(Tree.children(nodes, of: "f", manual: true).map(\.id), ["a", "c"])
        // A folder can't go into itself.
        XCTAssertEqual(Tree.move(nodes, id: "f", to: "f", before: nil), nodes)
        XCTAssertEqual(Tree.remove(nodes, id: "f").map(\.id), ["b"])
    }

    func testFlattenAndExpand() {
        var f = node("f", .folder, "F", nil, 0)
        f.collapsed = true
        let nodes = [f, node("x", .ssh, "x", "f", 0), node("y", .ssh, "y", nil, 1)]
        XCTAssertEqual(Tree.flatten(nodes, manual: true).map(\.node.id), ["f", "y"])
        let opened = Tree.expand(nodes, to: "x")!
        XCTAssertEqual(Tree.flatten(opened, manual: true).map { "\($0.node.id)\($0.depth)" }, ["f0", "x1", "y0"])
        XCTAssertNil(Tree.expand(opened, to: "x"))
    }

    func testFolderInsideAFolderFollowsTheOneAboveOrGoesWithoutVpn() {
        var top = node("top", .folder, "Acme", nil, 0)
        top.vpn = "Corp"
        var inner = node("inner", .folder, "Lab", "top", 0)
        let conn = node("srv", .ssh, "srv", "inner", 0)
        // Nothing chosen on the inner folder: the VPN of the folder above.
        XCTAssertEqual(Tree.vpn(for: conn, in: [top, inner, conn]), "Corp")
        XCTAssertEqual(Tree.vpnAbove(inner, in: [top, inner, conn]), "Corp")
        XCTAssertNil(Tree.vpnAbove(top, in: [top, inner, conn]))
        // "No VPN" on the inner folder wins over the folder above.
        inner.folderWithoutVpn = true
        XCTAssertTrue(inner.folderWithoutVpn)
        XCTAssertNil(Tree.vpn(for: conn, in: [top, inner, conn]))
        // What is above the inner folder is still the outer one's VPN.
        XCTAssertEqual(Tree.vpnAbove(inner, in: [top, inner, conn]), "Corp")
        // A connection's own choice is not touched by it.
        var own = conn
        own.vpnMode = .custom
        own.vpn = "Other"
        XCTAssertEqual(Tree.vpn(for: own, in: [top, inner, own]), "Other")
        // Its own VPN on the inner folder again.
        inner.folderWithoutVpn = false
        inner.vpn = "Lab VPN"
        XCTAssertFalse(inner.folderWithoutVpn)
        XCTAssertEqual(Tree.vpn(for: conn, in: [top, inner, conn]), "Lab VPN")
        // The setting is a folder's: a connection's "none" is its own mode, not this.
        var plain = conn
        plain.vpnMode = .none
        XCTAssertFalse(plain.folderWithoutVpn)
    }

    func testVpnInheritance() {
        var f = node("f", .folder, "F", nil, 0)
        f.vpn = "Corp"
        var own = node("b", .ssh, "b", "f", 1)
        own.vpnMode = .custom
        own.vpn = "Other"
        var none = node("c", .ssh, "c", "f", 2)
        none.vpnMode = .none
        let nodes = [f, node("a", .ssh, "a", "f", 0), own, none]
        XCTAssertEqual(Tree.vpn(for: nodes[1], in: nodes), "Corp")
        XCTAssertEqual(Tree.vpn(for: own, in: nodes), "Other")
        XCTAssertNil(Tree.vpn(for: none, in: nodes))
        XCTAssertEqual(Tree.companyVpns(nodes), ["Corp", "Other"])
    }
}

final class VaultStoreTests: XCTestCase {
    func testNewVaultAndPasswords() throws {
        let dir = tempDir()
        let store = VaultStore(paths: VaultPaths(documents: dir.appendingPathComponent("docs"), support: dir.appendingPathComponent("sup")))
        XCTAssertEqual(try store.open(), .unlocked)
        var n = Node(kind: .ssh, name: "s", parentId: nil, order: 0)
        n.password = try store.encrypt("secret")
        try store.save(nodes: [n])

        let again = VaultStore(paths: store.paths)
        XCTAssertEqual(try again.open(), .unlocked)
        XCTAssertEqual(try again.decrypt(again.nodes[0].password!), "secret")

        try again.enableMasterPassword("m1")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.paths.keyFile.path))
        // Without this Mac's copy of the key the password is asked for.
        try FileManager.default.removeItem(at: store.paths.rememberedFile)
        let locked = VaultStore(paths: store.paths)
        XCTAssertEqual(try locked.open(), .locked)
        XCTAssertThrowsError(try locked.unlock(password: "bad")) { XCTAssertEqual($0 as? VaultError, .wrongPassword) }
        try locked.unlock(password: "m1")
        XCTAssertEqual(try locked.decrypt(locked.nodes[0].password!), "secret")
        try locked.changeMasterPassword(current: "m1", to: "m2")
        XCTAssertFalse(locked.isMasterPassword("m1"))
        let open = VaultStore(paths: store.paths)
        XCTAssertEqual(try open.open(), .unlocked)
        XCTAssertEqual(try open.decrypt(open.nodes[0].password!), "secret")
    }

    /// 0.90: the Orkestro X folders are copied once into the new ones; the old stay as they are.
    func testCarryOverFromOrkestroX() throws {
        let dir = tempDir()
        let old = VaultPaths(documents: dir.appendingPathComponent("x"), support: dir.appendingPathComponent("xsup"))
        let fm = FileManager.default
        try fm.createDirectory(at: old.backupDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: old.keyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: fixture("key-vault.orkestro"), to: old.vault)
        try fm.copyItem(at: fixture("key-vault.key"), to: old.keyFile)
        try Data("b".utf8).write(to: old.backupDir.appendingPathComponent("Connections-backup.orkestro"))
        let before = try Data(contentsOf: old.vault)

        let new = VaultPaths(documents: dir.appendingPathComponent("o"), support: dir.appendingPathComponent("osup"))
        XCTAssertTrue(try VaultPaths.carryOver(from: old, to: new))
        XCTAssertTrue(fm.fileExists(atPath: new.backupDir.appendingPathComponent("Connections-backup.orkestro").path))
        let store = VaultStore(paths: new)
        _ = try store.open()
        XCTAssertEqual(store.status, .unlocked)
        XCTAssertEqual(try store.decrypt(store.nodes.first { $0.id == "r1" }!.password!), "P@ss wörd")
        XCTAssertEqual(try Data(contentsOf: old.vault), before)
        XCTAssertTrue(fm.fileExists(atPath: old.keyFile.path))
        // Once: the new folder has its file now.
        XCTAssertFalse(try VaultPaths.carryOver(from: old, to: new))
        // Nothing to copy from.
        let empty = VaultPaths(documents: dir.appendingPathComponent("none"), support: dir.appendingPathComponent("nonesup"))
        XCTAssertFalse(try VaultPaths.carryOver(from: empty, to: VaultPaths(documents: dir.appendingPathComponent("n2"), support: dir.appendingPathComponent("n2sup"))))
    }

    func testMergeAddsAndUpdates() throws {
        let dir = tempDir()
        let a = VaultStore(paths: VaultPaths(documents: dir.appendingPathComponent("a"), support: dir.appendingPathComponent("as")))
        let b = VaultStore(paths: VaultPaths(documents: dir.appendingPathComponent("b"), support: dir.appendingPathComponent("bs")))
        try a.open()
        try b.open()
        let f = Node(id: "F", kind: .folder, name: "Acme", parentId: nil, order: 0)
        var s = Node(id: "S", kind: .ssh, name: "web", parentId: "F", order: 0)
        s.host = "h"
        s.password = try b.encrypt("pw")
        try b.save(nodes: [f, s])
        XCTAssertEqual(try a.merge(from: b).added, 2)
        s.port = 2200
        try b.save(nodes: [f, s])
        let r = try a.merge(from: b)
        XCTAssertEqual(r.added, 0)
        XCTAssertEqual(r.updated, 1)
        XCTAssertEqual(a.nodes.count, 2)
        let merged = a.nodes.first { $0.kind == .ssh }!
        XCTAssertEqual(merged.port, 2200)
        XCTAssertEqual(try a.decrypt(merged.password!), "pw")
    }

    func testBackups() throws {
        let dir = tempDir()
        let store = VaultStore(paths: VaultPaths(documents: dir.appendingPathComponent("d"), support: dir.appendingPathComponent("s")))
        try store.open()
        XCTAssertNotNil(try store.autoBackupIfDue(frequency: "daily", keep: 2))
        XCTAssertNil(try store.autoBackupIfDue(frequency: "daily", keep: 2))
        XCTAssertNotNil(try store.autoBackupIfDue(frequency: "daily", keep: 2, now: Date().addingTimeInterval(2 * 86400)))
        try store.backup(label: "manual", keep: 2)
        XCTAssertEqual(store.listBackups().filter { $0.kind == .auto || $0.kind == .manual }.count, 2)
        XCTAssertNil(try store.backupIfNewVersion("0.1"))
        XCTAssertNotNil(try store.backupIfNewVersion("0.2"))
        XCTAssertEqual(store.listBackups().first { $0.kind == .update }?.version, "0.2")
        let name = store.listBackups().last!.name
        XCTAssertEqual(try store.restoreBackup(name), .unlocked)
        XCTAssertThrowsError(try store.restoreBackup("../x"))
    }

    /// Backups made one right after another don't replace each other (0.90).
    func testBackupsInOneSecondKeepBoth() throws {
        let dir = tempDir()
        let store = VaultStore(paths: VaultPaths(documents: dir.appendingPathComponent("d"), support: dir.appendingPathComponent("s")))
        _ = try store.open()
        let a = try store.backup(label: "manual", keep: 10)
        let b = try store.backup(label: "manual", keep: 10)
        let c = try store.backup(label: "manual", keep: 10)
        XCTAssertEqual(Set([a, b, c].map(\.lastPathComponent)).count, 3)
        XCTAssertEqual(store.listBackups().filter { $0.kind == .manual }.count, 3)
    }

    /// "Keep the last N" counts every backup, whatever its kind; one made without a number
    /// follows the setting in the file; the backup being restored is not thrown away by the
    /// "before the restore" one.
    func testKeepCountsEveryKind() throws {
        let dir = tempDir()
        let p = VaultPaths(documents: dir.appendingPathComponent("d"), support: dir.appendingPathComponent("s"))
        let store = VaultStore(paths: p)
        try store.open()
        var settings = store.settings
        settings.set("backupKeep", 3)
        try store.save(settings: settings)
        func add(_ stamp: String, _ label: String) throws {
            try writeAtomic(try Data(contentsOf: p.vault), to: p.backupDir.appendingPathComponent("Connections-\(stamp)-\(label).orkestro"))
        }
        try add("2026-01-01T00-00-00-000Z", "auto")
        try add("2026-01-02T00-00-00-000Z", "before-0.2")
        try add("2026-01-03T00-00-00-000Z", "restore")
        try add("2026-01-04T00-00-00-000Z", "manual")
        try store.backup(label: "before-0.3")
        XCTAssertEqual(store.listBackups().map(\.kind), [.update, .manual, .restore])
        // The oldest of the three is restored: it stays, though a fourth backup is made.
        let oldest = store.listBackups().last!.name
        XCTAssertEqual(try store.restoreBackup(oldest), .unlocked)
        XCTAssertEqual(store.listBackups().map(\.kind), [.restore, .update, .manual, .restore])
        XCTAssertTrue(store.listBackups().contains { $0.name == oldest })
        try store.backup(label: "auto")
        XCTAssertEqual(store.listBackups().map(\.kind), [.auto, .restore, .update])
    }

    func testStamp() {
        let d = Date(timeIntervalSince1970: 1_764_000_000.123)
        let s = VaultStore.stamp(d)
        XCTAssertEqual(s.count, 24)
        XCTAssertEqual(VaultStore.stampDate(s)!.timeIntervalSince1970, d.timeIntervalSince1970, accuracy: 0.002)
    }
}

final class L10nTests: XCTestCase {
    func testTablesHaveSameKeys() {
        XCTAssertEqual(Set(L.en.keys), Set(L.ru.keys))
    }

    func testTemplatesAndPlural() {
        L.lang = .ru
        defer { L.lang = .en }
        XCTAssertEqual(L.plural(1, "сервер", "сервера", "серверов"), "сервер")
        XCTAssertEqual(L.plural(3, "сервер", "сервера", "серверов"), "сервера")
        XCTAssertEqual(L.plural(11, "сервер", "сервера", "серверов"), "серверов")
        XCTAssertEqual(L.bytes(1536), "1,5 КБ")
        XCTAssertTrue(L.t("vault.newerSchema", 9).contains("9"))
        XCTAssertEqual(L.filesCount(1), "1 файл")
        XCTAssertEqual(L.filesCount(2), "2 файла")
        XCTAssertEqual(L.filesCount(5), "5 файлов")
        XCTAssertEqual(L.filesCount(21), "21 файл")
        L.lang = .en
        XCTAssertEqual(L.filesCount(1), "1 file")
        XCTAssertEqual(L.filesCount(2), "2 files")
    }
}
