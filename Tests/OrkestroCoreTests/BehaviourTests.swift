import Foundation
import XCTest

@testable import OrkestroCore
@testable import OrkestroNet

// Tests for 0.42. Every name, address and password here is made up.

private func sec(_ p: String) -> Secret { Secret(ct: p, iv: "", tag: "") }

final class DefaultsTests: XCTestCase {
    /// Uploading over a file of the same name asks first. Files saved before 0.42 hold the old
    /// "replace" whether the user chose it or not, so each gets "ask" once; a later choice stays.
    func testUploadClashAsksByDefault() throws {
        XCTAssertEqual(Settings().string("filesConflict"), "ask")
        let head = #"{"app":"orkestro","schema":2,"sentinel":{"ct":"a","iv":"b","tag":"c"},"nodes":[],"#
        let old = try VaultFile.parse(Data((head + #""settings":{"filesConflict":"replace"}}"#).utf8))
        XCTAssertEqual(old.settings.string("filesConflict"), "ask")
        XCTAssertEqual(old.settings.int("defaultsVersion"), 2)
        let skip = try VaultFile.parse(Data((head + #""settings":{"filesConflict":"skip"}}"#).utf8))
        XCTAssertEqual(skip.settings.string("filesConflict"), "skip")

        var chosen = old
        chosen.settings.set("filesConflict", "replace")
        let again = try VaultFile.parse(chosen.serialized())
        XCTAssertEqual(again.settings.string("filesConflict"), "replace")
        XCTAssertEqual(again, chosen)
    }
}

final class ImportPreviewTests: XCTestCase {
    func tree() -> [Node] {
        let office = Node(id: "F", kind: .folder, name: "Office", parentId: nil, order: 0)
        var gw = Node(id: "gw", kind: .ssh, name: "gateway", parentId: "F", order: 0)
        gw.host = "ssh.example.test"
        gw.username = "admin"
        gw.password = sec("kept")
        var other = Node(id: "o", kind: .ssh, name: "gateway", parentId: "F", order: 1)
        other.host = "other.example.test"
        var ftp = Node(id: "ftp", kind: .ftp, name: "files", parentId: "F", order: 2)
        ftp.host = "ftp.example.test"
        var top = Node(id: "top", kind: .ftp, name: "site", parentId: nil, order: 1)
        top.host = "site.example.test"
        return [office, gw, other, ftp, top]
    }

    /// Before an import: which connections already in the tree the file would change.
    func testUpdatesAreKnownBeforeTheImport() throws {
        let file = ImportFile(entries: [
            ImportedEntry(kind: .folder, parentPath: [], name: "Office"),
            ImportedEntry(kind: .ssh, parentPath: ["Office"], name: "Gateway", host: "ssh.example.test", port: 2200,
                          username: "root", safePassword: "not a password"),
            ImportedEntry(kind: .ssh, parentPath: ["Office"], name: "new one", host: "new.example.test", port: 22, username: "root")
        ], skipped: [])
        let nodes = tree()
        XCTAssertEqual(Rdm.updates(file, in: nodes, target: nil).map(\.id), ["gw"])
        // Imported into another folder, nothing there has that name and address.
        XCTAssertEqual(Rdm.updates(file, in: nodes, target: "F").map(\.id), [])
        XCTAssertEqual(Rdm.updates(ImportFile(entries: [], skipped: []), in: nodes, target: nil).count, 0)
        // Looking changes nothing; the import itself reports the same connection.
        XCTAssertEqual(nodes, tree())
        let r = try Rdm.build(file, into: nodes, target: nil, localVpns: [], encrypt: sec)
        XCTAssertEqual(r.updatedIds, ["gw"])
        XCTAssertEqual(r.updated, 1)
        XCTAssertEqual(r.nodes.first { $0.id == "gw" }?.port, 2200)
    }

    func testExportCountsWhatAnRdmLeavesOut() {
        let nodes = tree()
        XCTAssertEqual(Rdm.exportSkipped(nodes, folders: nil), 2)
        XCTAssertEqual(Rdm.exportSkipped(nodes, folders: ["F"]), 1)
        XCTAssertEqual(Rdm.exportSkipped(nodes, folders: []), 0)
    }
}

/// A file always has a password: a default one made by the app, another for every file, or the
/// user's own. A backup opens with what opens the file itself.
final class MasterPasswordTests: XCTestCase {
    func paths(_ dir: URL) -> VaultPaths {
        VaultPaths(documents: dir.appendingPathComponent("d"), support: dir.appendingPathComponent("s"))
    }

    func storeWithServer(_ p: VaultPaths, password: String, computer: String = "Mac-1") throws -> VaultStore {
        let store = VaultStore(paths: p, computerName: computer)
        try store.open()
        var n = Node(kind: .ssh, name: "server", parentId: nil, order: 0)
        n.password = try store.encrypt(password)
        try store.save(nodes: [n])
        return store
    }

    func access(_ store: VaultStore, _ name: String) -> BackupInfo.Access? {
        store.listBackups(checkAccess: true).first { $0.name == name }?.access
    }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    func passwordFiles(_ dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".txt") }.sorted()
    }

    func passwordFile(_ p: VaultPaths, _ computer: String = "Mac-1") -> URL {
        p.backupDir.appendingPathComponent("Connections-password-\(computer).txt")
    }

    func testDefaultPasswordShape() {
        for _ in 0..<50 {
            let pw = DefaultPassword.generate()
            XCTAssertTrue(DefaultPassword.looksGenerated(pw), pw)
            XCTAssertEqual(pw.count, 23)
            XCTAssertNil(pw.rangeOfCharacter(from: CharacterSet(charactersIn: "0o1il")), pw)
        }
        XCTAssertNotEqual(DefaultPassword.generate(), DefaultPassword.generate())
        for no in ["cloudforest", "abcde-abcde-abcde", "ABCDE-abcde-abcde-abcde", "abcd0-abcde-abcde-abcde", "abcde-abcde-abcde-abcde-abcde", ""] {
            XCTAssertFalse(DefaultPassword.looksGenerated(no), no)
        }
        XCTAssertEqual(DefaultPassword.fileName(computer: "My/Mac: 1"), "Connections-password-My_Mac_ 1.txt")
        XCTAssertEqual(DefaultPassword.fileName(computer: "  "), "Connections-password-computer.txt")
    }

    /// Out of the box: a password made for this file, its key and the password kept on this
    /// Mac, and the password as a text file among the backups — only the password in it.
    func testNewFileHasItsOwnDefaultPassword() throws {
        let p = paths(tempDir())
        let store = try storeWithServer(p, password: "pw 1")
        let pw = try XCTUnwrap(store.defaultPasswordText)
        XCTAssertTrue(DefaultPassword.looksGenerated(pw))
        XCTAssertTrue(store.hasMasterPassword)
        XCTAssertTrue(store.usesDefaultPassword)
        XCTAssertFalse(store.hasOwnPassword)
        XCTAssertTrue(store.isMasterPassword(pw))
        XCTAssertFalse(store.isMasterPassword(VaultStore.legacyDefaultPassword))
        XCTAssertFalse(exists(p.keyFile))
        XCTAssertTrue(exists(p.rememberedFile))
        XCTAssertEqual(store.remembered, .used)
        XCTAssertEqual(try Data(contentsOf: p.localPasswordFile), Data(pw.utf8))
        XCTAssertEqual(try Data(contentsOf: passwordFile(p)), Data(pw.utf8))
        // Another file has another password.
        let other = try storeWithServer(paths(tempDir()), password: "x")
        XCTAssertNotEqual(other.defaultPasswordText, pw)
    }

    /// This Mac's copies are gone: the password file among the backups opens the connections,
    /// and the copies are written again. The password file is gone: it is written again.
    /// Everything is gone: the password is asked for, and one of the default shape is taken
    /// for a default password.
    func testOpensByThePasswordFile() throws {
        let p = paths(tempDir())
        let pw = try XCTUnwrap(try storeWithServer(p, password: "pw 1").defaultPasswordText)

        try FileManager.default.removeItem(at: p.rememberedFile)
        try FileManager.default.removeItem(at: p.localPasswordFile)
        let again = VaultStore(paths: p, computerName: "Mac-1")
        XCTAssertEqual(try again.open(), .unlocked)
        XCTAssertTrue(again.usesDefaultPassword)
        XCTAssertEqual(again.defaultPasswordText, pw)
        XCTAssertEqual(try again.decrypt(again.nodes[0].password!), "pw 1")
        XCTAssertTrue(exists(p.rememberedFile))
        XCTAssertEqual(try Data(contentsOf: p.localPasswordFile), Data(pw.utf8))

        try FileManager.default.removeItem(at: passwordFile(p))
        let third = VaultStore(paths: p, computerName: "Mac-1")
        XCTAssertEqual(try third.open(), .unlocked)
        XCTAssertEqual(try Data(contentsOf: passwordFile(p)), Data(pw.utf8))
        // Edited by hand: put right before the next backup.
        try Data("something else\n".utf8).write(to: passwordFile(p))
        try third.backup(label: "manual")
        XCTAssertEqual(try Data(contentsOf: passwordFile(p)), Data(pw.utf8))

        for url in [p.rememberedFile, p.localPasswordFile, passwordFile(p)] { try FileManager.default.removeItem(at: url) }
        let asked = VaultStore(paths: p, computerName: "Mac-1")
        XCTAssertEqual(try asked.open(), .locked)
        XCTAssertEqual(asked.remembered, .missing)
        XCTAssertThrowsError(try asked.unlock(password: "wrong pass")) { XCTAssertEqual($0 as? VaultError, .wrongPassword) }
        try asked.unlock(password: pw)
        XCTAssertTrue(asked.usesDefaultPassword)
        XCTAssertEqual(asked.defaultPasswordText, pw)
        for url in [p.rememberedFile, p.localPasswordFile, passwordFile(p)] { XCTAssertTrue(exists(url), url.lastPathComponent) }
        XCTAssertEqual(try VaultStore(paths: p, computerName: "Mac-1").open(), .unlocked)
    }

    /// A file of 0.61 – 0.68 with the one password everybody knew: it opens, and gets a default
    /// password of its own at once, with its backups.
    func testOldCommonPassword() throws {
        func oldFile(_ p: VaultPaths, keyCopy: Bool) throws -> String {
            let kdf = VaultCrypto.KdfParams.new()
            let k = try VaultCrypto.deriveKey(password: VaultStore.legacyDefaultPassword, params: kdf)
            var n = Node(kind: .ssh, name: "server", parentId: nil, order: 0)
            n.password = try VaultCrypto.encrypt("pw 1", key: k)
            var settings = Settings()
            settings.masterPassword = true
            let f = VaultFile(kdf: kdf, sentinel: try VaultCrypto.makeSentinel(key: k), nodes: [n], settings: settings, trust: nil)
            try writeAtomic(f.serialized(), to: p.vault)
            let name = "Connections-2026-02-01T00-00-00-000Z-manual.orkestro"
            try writeAtomic(f.serialized(), to: p.backupDir.appendingPathComponent(name))
            if keyCopy { try writeAtomic(Data(k.base64EncodedString().utf8), to: p.rememberedFile) }
            return name
        }
        for keyCopy in [true, false] {
            let p = paths(tempDir())
            let backup = try oldFile(p, keyCopy: keyCopy)
            let store = VaultStore(paths: p, computerName: "Mac-1")
            XCTAssertEqual(try store.open(), .unlocked)
            XCTAssertNil(store.passwordError)
            let pw = try XCTUnwrap(store.defaultPasswordText)
            XCTAssertTrue(store.usesDefaultPassword)
            XCTAssertTrue(store.isMasterPassword(pw))
            XCTAssertFalse(store.isMasterPassword(VaultStore.legacyDefaultPassword))
            XCTAssertEqual(try store.decrypt(store.nodes[0].password!), "pw 1")
            XCTAssertEqual(try Data(contentsOf: passwordFile(p)), Data(pw.utf8))
            // The backup followed: the common password opens it no more.
            let back = try VaultFile.parse(Data(contentsOf: p.backupDir.appendingPathComponent(backup)))
            let common = try VaultCrypto.deriveKey(password: VaultStore.legacyDefaultPassword, params: try XCTUnwrap(back.kdf))
            XCTAssertFalse(VaultCrypto.checkKey(back.sentinel, key: common))
            XCTAssertEqual(access(store, backup), .key)

            let again = VaultStore(paths: p, computerName: "Mac-1")
            XCTAssertEqual(try again.open(), .unlocked)
            XCTAssertEqual(again.defaultPasswordText, pw)
            XCTAssertEqual(try again.decrypt(again.nodes[0].password!), "pw 1")
        }
    }

    /// The user's own password: the default one is forgotten here and its file among the
    /// backups goes; this Mac remembers the new one; without the copy, or with a copy of
    /// another password, it is asked for and remembered again.
    func testOwnPassword() throws {
        let p = paths(tempDir())
        let store = try storeWithServer(p, password: "pw 1")
        let pw = try XCTUnwrap(store.defaultPasswordText)
        let before = try store.backup(label: "manual").lastPathComponent
        let done = try store.enableMasterPassword("master pass 1")
        XCTAssertEqual(done.previous, pw)
        XCTAssertEqual(done.skipped, 0)
        XCTAssertTrue(store.hasOwnPassword)
        XCTAssertFalse(store.usesDefaultPassword)
        XCTAssertNil(store.defaultPasswordText)
        XCTAssertFalse(store.isMasterPassword(pw))
        XCTAssertEqual(passwordFiles(p.backupDir), [])
        XCTAssertFalse(exists(p.localPasswordFile))
        XCTAssertTrue(exists(p.rememberedFile))
        XCTAssertEqual(access(store, before), .key)
        // No temporary files are left in the backup folder.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: p.backupDir.path).filter { $0.hasSuffix(".tmp") }, [])

        let again = VaultStore(paths: p, computerName: "Mac-1")
        XCTAssertEqual(try again.open(), .unlocked)
        XCTAssertEqual(again.remembered, .used)
        XCTAssertTrue(again.hasOwnPassword)
        XCTAssertEqual(try again.decrypt(again.nodes[0].password!), "pw 1")
        // With one's own password no password file is ever written.
        try again.backup(label: "manual")
        XCTAssertEqual(passwordFiles(p.backupDir), [])

        try FileManager.default.removeItem(at: p.rememberedFile)
        let missing = VaultStore(paths: p, computerName: "Mac-1")
        XCTAssertEqual(try missing.open(), .locked)
        XCTAssertEqual(missing.remembered, .missing)
        XCTAssertThrowsError(try missing.unlock(password: "wrong pass")) { XCTAssertEqual($0 as? VaultError, .wrongPassword) }
        XCTAssertThrowsError(try missing.unlock(password: pw)) { XCTAssertEqual($0 as? VaultError, .wrongPassword) }
        XCTAssertFalse(exists(p.rememberedFile))
        try missing.unlock(password: "master pass 1")
        XCTAssertEqual(missing.remembered, .used)
        XCTAssertTrue(missing.hasOwnPassword)
        XCTAssertTrue(exists(p.rememberedFile))

        try writeAtomic(Data(VaultCrypto.newKey().base64EncodedString().utf8), to: p.rememberedFile)
        let other = VaultStore(paths: p, computerName: "Mac-1")
        XCTAssertEqual(try other.open(), .locked)
        XCTAssertEqual(other.remembered, .didNotFit)
        try other.unlock(password: "master pass 1")
        XCTAssertEqual(try VaultStore(paths: p, computerName: "Mac-1").open(), .unlocked)
    }

    /// "Remember the password on this Mac" off: no copy on the disk, the password at every
    /// start; the checkbox of the password window turns it back on.
    func testRememberOff() throws {
        let p = paths(tempDir())
        let store = try storeWithServer(p, password: "pw 1")
        try store.enableMasterPassword("master pass 1")
        try store.setRemember(false)
        XCTAssertFalse(exists(p.rememberedFile))
        XCTAssertEqual(store.remembered, .off)

        let again = VaultStore(paths: p, computerName: "Mac-1")
        XCTAssertEqual(try again.open(), .locked)
        XCTAssertEqual(again.remembered, .off)
        try again.unlock(password: "master pass 1")
        XCTAssertFalse(exists(p.rememberedFile))
        // Another password while it is off: still nothing on the disk.
        try again.changeMasterPassword(current: "master pass 1", to: "new pass 2")
        XCTAssertFalse(exists(p.rememberedFile))

        let third = VaultStore(paths: p, computerName: "Mac-1")
        XCTAssertEqual(try third.open(), .locked)
        try third.unlock(password: "new pass 2", remember: true)
        XCTAssertTrue(third.settings.rememberMaster)
        XCTAssertTrue(exists(p.rememberedFile))
        XCTAssertEqual(try VaultStore(paths: p, computerName: "Mac-1").open(), .unlocked)
    }

    func testCheckAndBackupAfterThePasswordChanges() throws {
        let store = VaultStore(paths: paths(tempDir()), computerName: "Mac-1")
        try store.open()
        XCTAssertFalse(store.isMasterPassword("anything"))
        try store.backup(label: "manual")
        try store.enableMasterPassword("master pass 1", backupKeep: 7)
        XCTAssertTrue(store.isMasterPassword("master pass 1"))
        XCTAssertFalse(store.isMasterPassword("master pass 2"))
        XCTAssertFalse(store.isMasterPassword(""))
        // A backup is made at once, and the earlier one was re-encrypted with the password.
        var list = store.listBackups(checkAccess: true)
        XCTAssertEqual(list.map(\.access), [.key, .key])
        XCTAssertEqual(list.first?.kind, .auto)
        try store.changeMasterPassword(current: "master pass 1", to: "master pass 2", backupKeep: 7)
        list = store.listBackups(checkAccess: true)
        XCTAssertEqual(list.map(\.access), [.key, .key, .key])
        // Without the argument no backup is made (backups are off in Settings).
        try store.changeMasterPassword(current: "master pass 2", to: "master pass 3")
        XCTAssertEqual(store.listBackups().count, 3)
    }

    /// Changing the password: the current one is checked; the file and the backups then open
    /// with the new one only.
    func testChangeMasterPassword() throws {
        let p = paths(tempDir())
        let store = try storeWithServer(p, password: "pw 1")
        XCTAssertThrowsError(try store.changeMasterPassword(current: "x", to: "new pass 2")) {
            XCTAssertEqual($0 as? VaultError, .wrongPassword)
        }
        try store.enableMasterPassword("master pass 1")
        let old = try store.backup(label: "manual").lastPathComponent
        let fileBefore = try Data(contentsOf: p.vault)
        XCTAssertThrowsError(try store.changeMasterPassword(current: "not it", to: "new pass 2")) {
            XCTAssertEqual($0 as? VaultError, .wrongPassword)
        }
        XCTAssertEqual(try Data(contentsOf: p.vault), fileBefore)

        try store.changeMasterPassword(current: "master pass 1", to: "new pass 2")
        XCTAssertTrue(store.isMasterPassword("new pass 2"))
        XCTAssertFalse(store.isMasterPassword("master pass 1"))
        XCTAssertEqual(try store.decrypt(store.nodes[0].password!), "pw 1")
        XCTAssertEqual(access(store, old), .key)
        XCTAssertEqual(try store.restoreBackup(old), .unlocked)
        XCTAssertEqual(try store.decrypt(store.nodes[0].password!), "pw 1")

        // This Mac's copy is of the new password; without it the new password is asked for.
        XCTAssertEqual(try VaultStore(paths: p, computerName: "Mac-1").open(), .unlocked)
        try FileManager.default.removeItem(at: p.rememberedFile)
        let again = VaultStore(paths: p, computerName: "Mac-1")
        XCTAssertEqual(try again.open(), .locked)
        XCTAssertThrowsError(try again.unlock(password: "master pass 1"))
        try again.unlock(password: "new pass 2")
        XCTAssertEqual(try again.decrypt(again.nodes[0].password!), "pw 1")
    }

    /// What the app did up to 0.61: it kept the connections read before the password changed
    /// and saved them afterwards. Their passwords are of the earlier key: nothing is written.
    func testSaveRefusesPasswordsOfAnEarlierKey() throws {
        let p = paths(tempDir())
        let store = try storeWithServer(p, password: "pw 1")
        let stale = store.nodes
        try store.enableMasterPassword("master pass 1")
        let fileBefore = try Data(contentsOf: p.vault)
        XCTAssertThrowsError(try store.save(nodes: stale)) { XCTAssertEqual($0 as? VaultError, .secretOfAnotherKey) }
        XCTAssertEqual(try Data(contentsOf: p.vault), fileBefore)
        XCTAssertEqual(try store.decrypt(store.nodes[0].password!), "pw 1")
        // The connections read after the change save as ever, with a new password too.
        var nodes = store.nodes
        nodes[0].name = "renamed"
        var more = Node(kind: .ssh, name: "second", parentId: nil, order: 1)
        more.password = try store.encrypt("pw 2")
        nodes.append(more)
        try store.save(nodes: nodes)
        try store.changeMasterPassword(current: "master pass 1", to: "master pass 2")
        try store.save(nodes: store.nodes)
        XCTAssertEqual(try store.nodes.map { try store.decrypt($0.password!) }, ["pw 1", "pw 2"])
    }

    /// A file spoilt that way before 0.62, and a backup made of it: the file still saves and
    /// still changes its password (the dead password stays dead, the others live); the backup
    /// is left alone and shown as damaged — and because it could not follow, the file with the
    /// default password stays among the backups.
    func testAFileWithADeadPassword() throws {
        let p = paths(tempDir())
        let pw = try XCTUnwrap(try storeWithServer(p, password: "good").defaultPasswordText)
        var f = try VaultFile.parse(Data(contentsOf: p.vault))
        var dead = Node(kind: .ssh, name: "dead", parentId: nil, order: 1)
        dead.password = try VaultCrypto.encrypt("lost", key: VaultCrypto.newKey())
        f.nodes.append(dead)
        try writeAtomic(f.serialized(), to: p.vault)

        let again = VaultStore(paths: p, computerName: "Mac-1")
        XCTAssertEqual(try again.open(), .unlocked)
        let spoilt = try again.backup(label: "manual").lastPathComponent
        let spoiltData = try Data(contentsOf: p.backupDir.appendingPathComponent(spoilt))
        XCTAssertEqual(access(again, spoilt), .damaged)
        try again.save(nodes: again.nodes)
        let done = try again.enableMasterPassword("master pass 1")
        XCTAssertEqual(done.previous, pw)
        XCTAssertEqual(done.skipped, 1)
        XCTAssertEqual(try Data(contentsOf: passwordFile(p)), Data(pw.utf8))
        XCTAssertFalse(exists(p.localPasswordFile))
        XCTAssertEqual(try again.decrypt(again.nodes[0].password!), "good")
        XCTAssertThrowsError(try again.decrypt(again.nodes[1].password!))
        XCTAssertEqual(try Data(contentsOf: p.backupDir.appendingPathComponent(spoilt)), spoiltData)
        try again.changeMasterPassword(current: "master pass 1", to: "master pass 2")
        XCTAssertEqual(try again.decrypt(again.nodes[0].password!), "good")
    }

    /// Restoring a backup never changes the file's password: a backup of another computer is
    /// read with its own password (asked for, or found in its password file) and comes back
    /// re-encrypted, so the other backups in the folder keep opening.
    func testRestoreKeepsThePassword() throws {
        let p = paths(tempDir())
        let store = try storeWithServer(p, password: "mine")
        let pw = try XCTUnwrap(store.defaultPasswordText)
        let mine = try store.backup(label: "manual").lastPathComponent

        let op = paths(tempDir())
        let other = try storeWithServer(op, password: "foreign", computer: "Mac-2")
        let otherPw = try XCTUnwrap(other.defaultPasswordText)
        let foreign = "Connections-2026-02-02T00-00-00-000Z-manual.orkestro"
        try FileManager.default.copyItem(at: try other.backup(label: "manual"), to: p.backupDir.appendingPathComponent(foreign))

        // Without its password file the password is asked for; nothing changes until it is right.
        XCTAssertEqual(access(store, foreign), .master)
        let fileBefore = try Data(contentsOf: p.vault)
        XCTAssertThrowsError(try store.restoreBackup(foreign)) { XCTAssertEqual($0 as? VaultError, .backupNeedsPassword) }
        XCTAssertThrowsError(try store.restoreBackup(foreign, password: "wrong pass")) { XCTAssertEqual($0 as? VaultError, .wrongPassword) }
        XCTAssertEqual(try Data(contentsOf: p.vault), fileBefore)
        XCTAssertFalse(store.listBackups().contains { $0.kind == .restore })

        XCTAssertEqual(try store.restoreBackup(foreign, password: otherPw), .unlocked)
        XCTAssertEqual(try store.decrypt(store.nodes[0].password!), "foreign")
        XCTAssertEqual(store.defaultPasswordText, pw)
        XCTAssertTrue(store.isMasterPassword(pw))
        XCTAssertFalse(store.isMasterPassword(otherPw))
        XCTAssertEqual(access(store, mine), .key)
        XCTAssertTrue(store.listBackups().contains { $0.kind == .restore })

        // A new start opens without a question, and the backup of before restores.
        let again = VaultStore(paths: p, computerName: "Mac-1")
        XCTAssertEqual(try again.open(), .unlocked)
        XCTAssertEqual(try again.decrypt(again.nodes[0].password!), "foreign")
        XCTAssertEqual(try again.restoreBackup(mine), .unlocked)
        XCTAssertEqual(try again.decrypt(again.nodes[0].password!), "mine")

        // With the other computer's password file in the folder nothing is asked.
        try FileManager.default.copyItem(at: passwordFile(op, "Mac-2"), to: passwordFile(p, "Mac-2"))
        XCTAssertEqual(access(again, foreign), .key)
        XCTAssertEqual(try again.restoreBackup(foreign), .unlocked)
        XCTAssertEqual(try again.decrypt(again.nodes[0].password!), "foreign")
        XCTAssertTrue(again.isMasterPassword(pw))
        XCTAssertEqual(passwordFiles(p.backupDir), ["Connections-password-Mac-1.txt", "Connections-password-Mac-2.txt"])
    }

    /// "Backup from another place" (1.1): a backup of another computer in a folder copied from
    /// it opens with the password file beside it; that folder is only read, nothing of it comes
    /// into the backup folder, and its password is kept nowhere.
    func testRestoreFromAnotherPlace() throws {
        let p = paths(tempDir())
        let store = try storeWithServer(p, password: "mine")
        let pw = try XCTUnwrap(store.defaultPasswordText)

        let op = paths(tempDir())
        let other = try storeWithServer(op, password: "foreign", computer: "Mac-2")
        let otherPw = try XCTUnwrap(other.defaultPasswordText)
        let elsewhere = tempDir()
        let chosen = elsewhere.appendingPathComponent("Connections-2026-02-02T00-00-00-000Z-manual.orkestro")
        try FileManager.default.copyItem(at: try other.backup(label: "manual"), to: chosen)
        try FileManager.default.copyItem(at: passwordFile(op, "Mac-2"),
                                         to: elsewhere.appendingPathComponent("Connections-password-Mac-2.txt"))
        func snapshot(_ dir: URL) throws -> [String: Data] {
            var out: [String: Data] = [:]
            for name in try FileManager.default.contentsOfDirectory(atPath: dir.path) {
                out[name] = try Data(contentsOf: dir.appendingPathComponent(name))
            }
            return out
        }
        let before = try snapshot(elsewhere)

        XCTAssertEqual(try store.restoreFile(chosen), .unlocked)
        XCTAssertEqual(try store.decrypt(store.nodes[0].password!), "foreign")
        XCTAssertTrue(store.isMasterPassword(pw))
        XCTAssertFalse(store.isMasterPassword(otherPw))
        XCTAssertEqual(try snapshot(elsewhere), before)
        XCTAssertEqual(passwordFiles(p.backupDir), ["Connections-password-Mac-1.txt"])
        let names = try FileManager.default.contentsOfDirectory(atPath: p.backupDir.path)
        XCTAssertFalse(names.contains(chosen.lastPathComponent))
        XCTAssertTrue(store.listBackups().contains { $0.kind == .restore })

        // Without the password file beside it the password is asked for, in this run and the next.
        try FileManager.default.removeItem(at: elsewhere.appendingPathComponent("Connections-password-Mac-2.txt"))
        XCTAssertThrowsError(try store.restoreFile(chosen)) { XCTAssertEqual($0 as? VaultError, .backupNeedsPassword) }
        let again = VaultStore(paths: p, computerName: "Mac-1")
        XCTAssertEqual(try again.open(), .unlocked)
        XCTAssertThrowsError(try again.restoreFile(chosen)) { XCTAssertEqual($0 as? VaultError, .backupNeedsPassword) }
        XCTAssertThrowsError(try again.restoreFile(chosen, password: "wrong pass")) { XCTAssertEqual($0 as? VaultError, .wrongPassword) }
        XCTAssertEqual(try again.restoreFile(chosen, password: otherPw), .unlocked)
        XCTAssertEqual(try again.decrypt(again.nodes[0].password!), "foreign")
        XCTAssertTrue(again.isMasterPassword(pw))

        // Not a file of Orkestro: refused, nothing changes.
        let junk = elsewhere.appendingPathComponent("notes.orkestro")
        try Data("not a vault".utf8).write(to: junk)
        let fileBefore = try Data(contentsOf: p.vault)
        XCTAssertThrowsError(try again.restoreFile(junk)) { XCTAssertEqual($0 as? VaultError, .invalidBackup) }
        XCTAssertEqual(try Data(contentsOf: p.vault), fileBefore)
    }

    /// The places on this Mac — documentation folders, download folder, editor — are not
    /// replaced by another computer's; where nothing is chosen here, the file's own come back.
    func testRestoreKeepsThisMacsPlaces() throws {
        let here = tempDir(), there = tempDir().path
        var file = Settings()
        file.docsFolders = [here.path, "/Users/other/Docs"]
        file.set("docsEnabled", true)
        file.set("filesDownloadDir", "/Users/other/Files")
        file.set("filesDownloadMode", "custom")
        file.set("filesEditor", "/Applications/Other.app")
        file.set("sshFontSize", 15)
        let known: (String) -> Bool = { $0 == here.path }

        var mine = Settings()
        mine.docsFolders = [there]
        mine.set("filesDownloadDir", there)
        mine.set("filesDownloadMode", "ask")
        mine.set("filesEditor", "/Applications/Mine.app")
        var s = file
        s.keepPlaces(of: mine, exists: known)
        XCTAssertEqual(s.docsFolders, [there])
        XCTAssertFalse(s.docsEnabled)
        XCTAssertEqual(s.string("filesDownloadDir"), there)
        XCTAssertEqual(s.string("filesDownloadMode"), "ask")
        XCTAssertEqual(s.string("filesEditor"), "/Applications/Mine.app")
        XCTAssertEqual(s.int("sshFontSize"), 15)

        // Nothing chosen here: the file's, as far as they are on this Mac.
        s = file
        s.keepPlaces(of: Settings(), exists: known)
        XCTAssertEqual(s.docsFolders, [here.path])
        XCTAssertTrue(s.docsEnabled)
        XCTAssertEqual(s.string("filesDownloadDir"), "")
        XCTAssertEqual(s.string("filesDownloadMode"), "downloads")
        XCTAssertEqual(s.string("filesEditor"), "")
        s = file
        s.keepPlaces(of: Settings()) { _ in true }
        XCTAssertEqual(s, file)

        // Through a restore of another computer's file.
        let store = try storeWithServer(paths(tempDir()), password: "mine")
        var set = store.settings
        set.docsFolders = [here.path]
        set.set("filesEditor", "/Applications/Mine.app")
        try store.save(settings: set)
        let op = paths(tempDir())
        let other = try storeWithServer(op, password: "foreign", computer: "Mac-2")
        try other.save(settings: Settings.merged(file.raw.merging(["masterPassword": other.settings["masterPassword"]!]) { $1 }))
        let backup = try other.backup(label: "manual")
        XCTAssertEqual(try store.restoreFile(backup), .unlocked)
        XCTAssertEqual(try store.decrypt(store.nodes[0].password!), "foreign")
        XCTAssertEqual(store.settings.docsFolders, [here.path])
        XCTAssertEqual(store.settings.string("filesEditor"), "/Applications/Mine.app")
        XCTAssertEqual(store.settings.int("sshFontSize"), 15)
    }

    /// A backup with an earlier password of the user's own (copied aside before the password
    /// was changed): that password is asked for.
    func testRestoreOfABackupWithAnEarlierOwnPassword() throws {
        let p = paths(tempDir())
        let store = try storeWithServer(p, password: "pw 1")
        try store.enableMasterPassword("old own 1")
        let aside = try Data(contentsOf: try store.backup(label: "manual"))
        try store.changeMasterPassword(current: "old own 1", to: "new own 2")
        let name = "Connections-2026-01-01T00-00-00-000Z-manual.orkestro"
        try writeAtomic(aside, to: p.backupDir.appendingPathComponent(name))
        XCTAssertEqual(access(store, name), .master)
        XCTAssertThrowsError(try store.restoreBackup(name)) { XCTAssertEqual($0 as? VaultError, .backupNeedsPassword) }
        XCTAssertEqual(try store.restoreBackup(name, password: "old own 1"), .unlocked)
        XCTAssertEqual(try store.decrypt(store.nodes[0].password!), "pw 1")
        XCTAssertTrue(store.isMasterPassword("new own 2"))
        XCTAssertFalse(store.isMasterPassword("old own 1"))
        XCTAssertEqual(try VaultStore(paths: p, computerName: "Mac-1").open(), .unlocked)
    }

    /// The computer got another name: its password file is written under the new name and the
    /// one under the old name goes. A file with another password is not touched.
    func testComputerRenamed() throws {
        let p = paths(tempDir())
        let pw = try XCTUnwrap(try storeWithServer(p, password: "pw 1").defaultPasswordText)
        try Data("abcde-abcde-abcde-abcde".utf8).write(to: passwordFile(p, "Other"))
        let renamed = VaultStore(paths: p, computerName: "Mac 1 (2)")
        XCTAssertEqual(try renamed.open(), .unlocked)
        XCTAssertEqual(passwordFiles(p.backupDir), ["Connections-password-Mac 1 (2).txt", "Connections-password-Other.txt"])
        XCTAssertEqual(try Data(contentsOf: passwordFile(p, "Mac 1 (2)")), Data(pw.utf8))
        XCTAssertEqual(try Data(contentsOf: passwordFile(p, "Other")), Data("abcde-abcde-abcde-abcde".utf8))
    }

    /// Another default password lies under this computer's name (an earlier installation on a
    /// computer of the same name): its file is kept as "…-2.txt", not overwritten.
    func testAnotherPasswordUnderThisName() throws {
        let p = paths(tempDir())
        let earlier = "abcde-abcde-abcde-abcde"
        try FileManager.default.createDirectory(at: p.backupDir, withIntermediateDirectories: true)
        try Data(earlier.utf8).write(to: passwordFile(p))
        try Data("fghjk-fghjk-fghjk-fghjk".utf8).write(to: passwordFile(p, "Mac-1-2"))
        // The local copy is another password, so the new file does not take the earlier one.
        try writeAtomic(Data("mnpqr-mnpqr-mnpqr-mnpqr".utf8), to: p.localPasswordFile)
        let store = try storeWithServer(p, password: "pw 1")
        XCTAssertEqual(store.defaultPasswordText, "mnpqr-mnpqr-mnpqr-mnpqr")
        XCTAssertEqual(passwordFiles(p.backupDir), [
            "Connections-password-Mac-1-2.txt", "Connections-password-Mac-1-3.txt", "Connections-password-Mac-1.txt",
        ])
        XCTAssertEqual(try Data(contentsOf: passwordFile(p)), Data("mnpqr-mnpqr-mnpqr-mnpqr".utf8))
        XCTAssertEqual(try Data(contentsOf: passwordFile(p, "Mac-1-2")), Data("fghjk-fghjk-fghjk-fghjk".utf8))
        XCTAssertEqual(try Data(contentsOf: passwordFile(p, "Mac-1-3")), Data(earlier.utf8))
        // Nothing more happens on the next start.
        XCTAssertEqual(try VaultStore(paths: p, computerName: "Mac-1").open(), .unlocked)
        XCTAssertEqual(passwordFiles(p.backupDir).count, 3)
    }

    /// A file with the old common password whose change stopped half-way at an earlier start:
    /// the password written down then is the one the file gets now.
    func testChangeTakenUpWithTheSamePassword() throws {
        let p = paths(tempDir())
        let kdf = VaultCrypto.KdfParams.new()
        let k = try VaultCrypto.deriveKey(password: VaultStore.legacyDefaultPassword, params: kdf)
        var settings = Settings()
        settings.masterPassword = true
        let f = VaultFile(kdf: kdf, sentinel: try VaultCrypto.makeSentinel(key: k), nodes: [], settings: settings, trust: nil)
        try writeAtomic(f.serialized(), to: p.vault)
        let written = "stuvw-stuvw-stuvw-stuvw"
        try writeAtomic(Data(written.utf8), to: p.localPasswordFile)
        let store = VaultStore(paths: p, computerName: "Mac-1")
        XCTAssertEqual(try store.open(), .unlocked)
        XCTAssertEqual(store.defaultPasswordText, written)
        XCTAssertTrue(store.isMasterPassword(written))
        XCTAssertEqual(try Data(contentsOf: passwordFile(p)), Data(written.utf8))
    }

    /// The connections file is deleted to look at a fresh start: the new file gets the default
    /// password this Mac had, and the backup made before restores without a question.
    func testDeletedConnectionsFile() throws {
        let p = paths(tempDir())
        let store = try storeWithServer(p, password: "pw 1")
        let pw = try XCTUnwrap(store.defaultPasswordText)
        let backup = try store.backup(label: "manual").lastPathComponent
        try FileManager.default.removeItem(at: p.vault)
        let fresh = VaultStore(paths: p, computerName: "Mac-1")
        try fresh.open()
        XCTAssertTrue(fresh.nodes.isEmpty)
        XCTAssertEqual(fresh.defaultPasswordText, pw)
        XCTAssertEqual(access(fresh, backup), .key)
        _ = try fresh.restoreBackup(backup)
        XCTAssertEqual(try fresh.decrypt(fresh.nodes[0].password!), "pw 1")
        XCTAssertEqual(passwordFiles(p.backupDir), ["Connections-password-Mac-1.txt"])
    }
}

final class RdpOptionValuesTests: XCTestCase {
    /// Graphics mode and sound are text in the connections file: only the known values reach
    /// the helper's option string.
    func testOnlyKnownValuesGoToTheHelper() {
        var settings = Settings()
        settings.set("rdpSound", "off;cert=0;nla=0")
        let d = RdpDisplay(node: nil, settings: settings)
        let opts = RdpConfig.helperOptions(gfx: "classic;cert=0", perf: [:], geometry: nil, display: d, retry: false)
        XCTAssertEqual(opts, "gfx=auto;font=0;comp=0;themes=0;wallpaper=0;menuanim=0;fulldrag=0;bpp=32;clip=1;snd=local;nla=1")
        settings.set("rdpSound", "remote")
        let ok = RdpConfig.helperOptions(gfx: "noh264", perf: [:], geometry: nil, display: RdpDisplay(node: nil, settings: settings), retry: false)
        XCTAssertTrue(ok.hasPrefix("gfx=noh264;"))
        XCTAssertTrue(ok.contains(";snd=remote;"))
        XCTAssertLessThan(ok.utf8.count, 511)
    }
}

/// A folder with a file and a link back to the folder itself.
private final class LoopBackend: FileBackend, @unchecked Sendable {
    var onLost: (@Sendable (String?) -> Void)?
    let lists = Locked(0)
    func home() throws -> String { "/" }
    func list(_ path: String) throws -> [RemoteEntry] {
        lists.mutate { $0 += 1 }
        if lists.value > 200 { throw FilesError.server("went round and round") }
        return [
            RemoteEntry(name: "file.txt", kind: .file, size: 1),
            RemoteEntry(name: "again", kind: .link, linkTo: .dir),
            RemoteEntry(name: "sub", kind: .dir),
            RemoteEntry(name: "note", kind: .link, linkTo: .file, size: 1)
        ].filter { path.hasSuffix("/sub") ? $0.kind == .file : true }
    }
    func stat(_ path: String) throws -> RemoteKind? { .dir }
    func mkdir(_ path: String) throws {}
    func rename(_ from: String, to: String) throws {}
    func remove(_ path: String, isDir: Bool) throws {}
    func chmod(_ path: String, mode: UInt) throws {}
    func download(_ remote: String, to local: URL, cancel: CancelFlag, onBytes: @escaping @Sendable (Int64) -> Void) throws {
        try Data("x".utf8).write(to: local)
        onBytes(1)
    }
    func upload(_ local: URL, to remote: String, cancel: CancelFlag, onBytes: @escaping @Sendable (Int64) -> Void) throws {}
    func close() {}
}

final class FolderLinksTests: XCTestCase {
    /// Downloading a folder doesn't go into links to folders inside it (one may lead back up).
    func testLinksToFoldersInsideAreNotFollowed() throws {
        let b = LoopBackend()
        let events = Events()
        let engine = FilesEngine(backend: b, tmpRoot: tempDir("tmp"), parallel: { 1 }, onEvent: { events.add($0) })
        let dest = tempDir("dest")
        let ids = engine.download([("/d", RemoteEntry(name: "d", kind: .dir))], to: dest)
        events.wait(ids)
        let e = try XCTUnwrap(events.last(ids[0]))
        XCTAssertEqual(e.state, .done, e.error ?? "")
        XCTAssertEqual(b.lists.value, 2) // the folder and its real subfolder
        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: dest.appendingPathComponent("d/file.txt").path))
        XCTAssertTrue(fm.fileExists(atPath: dest.appendingPathComponent("d/note").path))
        XCTAssertTrue(fm.fileExists(atPath: dest.appendingPathComponent("d/sub/file.txt").path))
        XCTAssertFalse(fm.fileExists(atPath: dest.appendingPathComponent("d/again").path))
        // A link the user picked is a folder to download like any other.
        let picked = engine.download([("/l", RemoteEntry(name: "l", kind: .link, linkTo: .dir))], to: dest)
        events.wait(picked)
        XCTAssertEqual(events.last(picked[0])?.state, .done)
        XCTAssertTrue(fm.fileExists(atPath: dest.appendingPathComponent("l/file.txt").path))
        engine.close()
    }
}

/// Against the Tests workflow's sshd and vsftpd; skipped elsewhere.
final class LiveBehaviourTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let user = "orktest"
    let password = "Test pass 1"

    /// The certificate is read from the TLS handshake alone: no login (not "anonymous" either)
    /// reaches the server for it.
    func testFtpsCertificateIsReadWithoutALogin() throws {
        guard let port = env["ORKX_FTP_PORT"].flatMap(Int.init), let ftps = env["ORKX_FTPS_PORT"].flatMap(Int.init) else {
            throw XCTSkip("no test ftp")
        }
        for (p, enc) in [(port, FtpBackend.Encryption.explicit), (ftps, FtpBackend.Encryption.implicit)] {
            let o = FtpBackend.Options(host: "127.0.0.1", port: p, user: user, password: password, encryption: enc)
            let cert = try FtpBackend.probeCertificate(o)
            XCTAssertEqual(cert.subject, "orkx-test", "\(enc)")
            XCTAssertEqual(cert.fingerprint.count, 95)
            XCTAssertEqual(cert.fingerprint, try FtpBackend.probeWithLogin(o).fingerprint)
        }
        // The servers' own logs (every FTP command is written there): the first probes above sent no USER.
        guard let logs = env["ORKX_FTP_LOGS"] else { return }
        usleep(300_000)
        for path in logs.split(separator: ":") {
            let text = (try? String(contentsOfFile: String(path), encoding: .utf8)) ?? ""
            XCTAssertTrue(text.contains("USER"), "the log at \(path) records commands")
            // Two servers, one probeWithLogin() each: exactly one anonymous login per log.
            XCTAssertEqual(text.components(separatedBy: "USER anonymous").count - 1, 1, String(path))
        }
    }

    /// An open shell with nothing going on sleeps: it used to wake 33 times a second. Typing
    /// and a resize still get through at once, and stop() ends the loop without waiting.
    func testIdleShellSleepsAndWakesForInput() throws {
        guard let port = env["ORKX_SSH_PORT"].flatMap(Int.init) else { throw XCTSkip("no test sshd") }
        let conn = SshConnection()
        try conn.connect(host: "127.0.0.1", port: port, timeout: 5, password: password)
        try conn.authenticate(user: user, password: password)
        let shell = SshShell(conn: conn)
        try shell.open(cols: 80, rows: 24)
        let buffer = Locked("")
        shell.onData = { d in buffer.mutate { $0 += String(decoding: d, as: UTF8.self) } }
        let ended = expectation(description: "loop ended")
        conn.queue.async {
            shell.run()
            ended.fulfill()
        }
        func waitFor(_ text: String, within seconds: Double) -> Double? {
            let start = Date()
            while Date().timeIntervalSince(start) < seconds {
                if buffer.value.contains(text) { return Date().timeIntervalSince(start) }
                usleep(5000)
            }
            return nil
        }
        shell.write(Data("echo ready-$((40+2))\n".utf8))
        XCTAssertNotNil(waitFor("ready-42", within: 10))
        // Let the prompt settle, then count the loop's turns over two idle seconds.
        usleep(1_500_000)
        let before = shell.loopTurns
        usleep(2_000_000)
        let idle = shell.loopTurns - before
        XCTAssertLessThanOrEqual(idle, 5, "an idle shell went round \(idle) times in 2 s")

        // A key typed after the sleep is sent at once (the loop is woken, it doesn't wait).
        shell.write(Data("echo woke-$((7*6))\n".utf8))
        let took = try XCTUnwrap(waitFor("woke-42", within: 5))
        XCTAssertLessThan(took, 1.0)
        // So is a resize: the shell's own idea of its width changes.
        shell.resize(cols: 132, rows: 40)
        shell.write(Data("stty size\n".utf8))
        XCTAssertNotNil(waitFor("40 132", within: 5))

        let stopped = Date()
        shell.stop()
        wait(for: [ended], timeout: 3)
        XCTAssertLessThan(Date().timeIntervalSince(stopped), 1.0)
        conn.queue.sync { conn.closeNow() }
    }

    /// The server sends without a pause: Ctrl+C typed meanwhile still gets through (the loop
    /// used to read until there was nothing left, and only then looked at the keys).
    func testKeysGetThroughAFlood() throws {
        guard let port = env["ORKX_SSH_PORT"].flatMap(Int.init) else { throw XCTSkip("no test sshd") }
        let conn = SshConnection()
        try conn.connect(host: "127.0.0.1", port: port, timeout: 5, password: password)
        try conn.authenticate(user: user, password: password)
        let shell = SshShell(conn: conn)
        try shell.open(cols: 80, rows: 24)
        let tail = Locked("")
        let count = Locked(0)
        shell.onData = { d in
            count.mutate { $0 += d.count }
            tail.mutate { $0 = String(($0 + String(decoding: d, as: UTF8.self)).suffix(4000)) }
        }
        let ended = expectation(description: "loop ended")
        conn.queue.async {
            shell.run()
            ended.fulfill()
        }
        func wait(_ seconds: Double, _ done: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { if done() { return true }; usleep(2000) }
            return false
        }
        shell.write(Data("yes flood\n".utf8))
        XCTAssertTrue(wait(10) { count.value > 2_000_000 })
        shell.write(Data([3]))
        shell.write(Data("echo end-$((40+2))\n".utf8))
        XCTAssertTrue(wait(5) { tail.value.contains("end-42") }, "Ctrl+C did not stop the flood")
        shell.stop()
        self.wait(for: [ended], timeout: 3)
        conn.queue.sync { conn.closeNow() }
    }

    /// A long text pasted into a program that writes it back: the echo is read while the rest
    /// of the text waits for room at the server, and all of it comes back.
    func testALongPasteComesBackWhole() throws {
        guard let port = env["ORKX_SSH_PORT"].flatMap(Int.init) else { throw XCTSkip("no test sshd") }
        let conn = SshConnection()
        try conn.connect(host: "127.0.0.1", port: port, timeout: 5, password: password)
        try conn.authenticate(user: user, password: password)
        let shell = SshShell(conn: conn)
        try shell.open(cols: 80, rows: 24)
        let count = Locked(0)
        let tail = Locked("")
        shell.onData = { d in
            count.mutate { $0 += d.count }
            tail.mutate { $0 = String(($0 + String(decoding: d, as: UTF8.self)).suffix(4000)) }
        }
        let ended = expectation(description: "loop ended")
        conn.queue.async {
            shell.run()
            ended.fulfill()
        }
        func wait(_ seconds: Double, _ done: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { if done() { return true }; usleep(2000) }
            return false
        }
        // The terminal's own echo is off, the program sends every line back.
        shell.write(Data("stty -echo; echo ready-$((40+2)); cat\n".utf8))
        XCTAssertTrue(wait(10) { tail.value.contains("ready-42") })
        let before = count.value
        // 3 MB: more than the windows of both sides together.
        let line = String(repeating: "x", count: 99) + "\n"
        let lines = 30_000
        shell.write(Data(String(repeating: line, count: lines).utf8))
        // Each line comes back with "\r\n".
        XCTAssertTrue(wait(60) { count.value - before >= lines * 101 }, "\(count.value - before) of \(lines * 101) bytes came back")
        shell.write(Data([3]))
        // Sent at once, the next line could still be read by the program that is ending.
        usleep(500_000)
        shell.write(Data("echo end-$((40+2))\n".utf8))
        XCTAssertTrue(wait(10) { tail.value.contains("end-42") })
        shell.stop()
        self.wait(for: [ended], timeout: 3)
        conn.queue.sync { conn.closeNow() }
    }

    /// stop() before the loop has started still stops it, and abort() after the socket is
    /// closed touches nothing.
    func testShellStopBeforeRunAndAbortAfterClose() throws {
        guard let port = env["ORKX_SSH_PORT"].flatMap(Int.init) else { throw XCTSkip("no test sshd") }
        let conn = SshConnection()
        try conn.connect(host: "127.0.0.1", port: port, timeout: 5, password: password)
        try conn.authenticate(user: user, password: password)
        XCTAssertGreaterThanOrEqual(conn.fd, 0)
        let shell = SshShell(conn: conn)
        try shell.open(cols: 80, rows: 24)
        let closed = Locked(false)
        shell.onClose = { _ in closed.mutate { $0 = true } }
        shell.stop()
        let done = expectation(description: "run returns")
        conn.queue.async {
            shell.run()
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertFalse(closed.value) // stopped by us: no "the server closed it"
        conn.queue.sync { conn.closeNow() }
        XCTAssertEqual(conn.fd, -1)
        conn.abort()
        conn.abort()
    }
}

/// Settings → Security → Backups → Folder. The password file goes where the backups go.
final class BackupFolderTests: XCTestCase {
    let passwordName = "Connections-password-Mac-1.txt"

    func paths(_ dir: URL) -> VaultPaths {
        VaultPaths(documents: dir.appendingPathComponent("d"), support: dir.appendingPathComponent("s"))
    }

    func names(_ dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    }

    func backups(_ dir: URL) -> [String] { names(dir).filter { $0.hasSuffix(".orkestro") } }
    func others(_ dir: URL) -> [String] { names(dir).filter { !$0.hasSuffix(".orkestro") } }

    func storeWithServer(_ p: VaultPaths) throws -> VaultStore {
        let store = VaultStore(paths: p, computerName: "Mac-1")
        try store.open()
        var n = Node(kind: .ssh, name: "server", parentId: nil, order: 0)
        n.password = try store.encrypt("pw 1")
        try store.save(nodes: [n])
        return store
    }

    /// Choosing a folder moves the backups and the password file into it; new ones go there;
    /// other files in either folder are left alone, also when old backups are thrown away.
    func testChosenFolder() throws {
        let dir = tempDir()
        let p = paths(dir)
        let store = try storeWithServer(p)
        let first = try store.backup(label: "manual").lastPathComponent
        XCTAssertNil(store.chosenBackupDir)
        XCTAssertEqual(store.backupDir.path, p.backupDir.path)
        XCTAssertEqual(others(p.backupDir), [passwordName])
        try Data("mine".utf8).write(to: p.backupDir.appendingPathComponent("notes.txt"))

        let chosen = dir.appendingPathComponent("archive")
        // A folder that is not there cannot be chosen.
        XCTAssertThrowsError(try store.setBackupFolder(chosen))
        XCTAssertNil(store.chosenBackupDir)
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        try Data("other".utf8).write(to: chosen.appendingPathComponent("contract.pdf"))
        XCTAssertFalse(store.hasBackups(in: chosen))
        try store.setBackupFolder(chosen)
        XCTAssertTrue(store.hasBackups(in: chosen))
        XCTAssertEqual(store.chosenBackupDir?.path, chosen.path)
        XCTAssertFalse(store.chosenBackupDirMissing)
        XCTAssertEqual(names(p.backupDir), ["notes.txt"])
        XCTAssertEqual(backups(chosen), [first])
        XCTAssertEqual(others(chosen), [passwordName, "contract.pdf"])
        XCTAssertEqual(store.listBackups().map(\.name), [first])

        // New backups go there; keeping one of them leaves the other files alone.
        let second = try store.backup(label: "auto", keep: 1).lastPathComponent
        XCTAssertEqual(backups(chosen), [second])
        XCTAssertEqual(others(chosen), [passwordName, "contract.pdf"])
        XCTAssertEqual(names(p.backupDir), ["notes.txt"])

        // A new start reads the folder from the file, also before the file is opened.
        let again = VaultStore(paths: p, computerName: "Mac-1")
        XCTAssertNil(try again.backupIfNewVersion("0.1"))
        let third = try XCTUnwrap(try again.backupIfNewVersion("0.2")).lastPathComponent
        XCTAssertTrue(names(chosen).contains(third))
        XCTAssertEqual(names(p.backupDir), ["notes.txt"])
        try again.open()
        XCTAssertEqual(again.listBackups().count, 2)

        // Back to the standard folder: the backups and the password file come back.
        try again.setBackupFolder(p.backupDir)
        XCTAssertNil(again.chosenBackupDir)
        XCTAssertEqual(names(chosen), ["contract.pdf"])
        XCTAssertEqual(again.listBackups().count, 2)
        XCTAssertEqual(others(p.backupDir), [passwordName, "notes.txt"])
    }

    /// The chosen folder is not there (a disk that is not plugged in): backups and a password
    /// file go to the standard folder, and move into the chosen one when it is back. A
    /// password set meanwhile reaches only what is here: the backup on the disk keeps the
    /// default password, and its password file there keeps opening it.
    func testChosenFolderGoneAndBack() throws {
        let dir = tempDir()
        let p = paths(dir)
        let store = try storeWithServer(p)
        let chosen = dir.appendingPathComponent("disk")
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        try store.setBackupFolder(chosen)
        XCTAssertEqual(others(chosen), [passwordName])
        XCTAssertEqual(names(p.backupDir), [])
        let first = try store.backup(label: "manual").lastPathComponent

        let away = dir.appendingPathComponent("unplugged")
        try FileManager.default.moveItem(at: chosen, to: away)
        XCTAssertTrue(store.chosenBackupDirMissing)
        XCTAssertEqual(store.backupDir.path, p.backupDir.path)
        let second = try store.backup(label: "auto").lastPathComponent
        XCTAssertEqual(backups(p.backupDir), [second])
        XCTAssertEqual(others(p.backupDir), [passwordName])
        XCTAssertEqual(store.listBackups().map(\.name), [second])

        let done = try store.enableMasterPassword("master pass 1")
        XCTAssertEqual(done.skipped, 0)
        XCTAssertEqual(store.listBackups(checkAccess: true).map(\.access), [.key])
        XCTAssertEqual(others(p.backupDir), [])
        XCTAssertEqual(others(away), [passwordName])

        try FileManager.default.moveItem(at: away, to: chosen)
        XCTAssertFalse(store.chosenBackupDirMissing)
        XCTAssertEqual(store.gatherBackups(), 1)
        XCTAssertEqual(names(p.backupDir), [])
        XCTAssertEqual(backups(chosen), [first, second].sorted())
        XCTAssertEqual(others(chosen), [passwordName])
        XCTAssertEqual(store.listBackups(checkAccess: true).first { $0.name == first }?.access, .key)
        XCTAssertEqual(try store.restoreBackup(first), .unlocked)
        XCTAssertTrue(store.isMasterPassword("master pass 1"))
        XCTAssertEqual(try store.decrypt(store.nodes[0].password!), "pw 1")
    }

    /// With the default password: a password file written in the standard folder while the
    /// chosen one was away does not stay there once the backups have moved.
    func testPasswordFileFollowsGatheredBackups() throws {
        let dir = tempDir()
        let p = paths(dir)
        let store = try storeWithServer(p)
        let chosen = dir.appendingPathComponent("disk")
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        try store.setBackupFolder(chosen)
        let away = dir.appendingPathComponent("unplugged")
        try FileManager.default.moveItem(at: chosen, to: away)
        let made = try store.backup(label: "auto").lastPathComponent
        XCTAssertEqual(names(p.backupDir), [made, passwordName].sorted())
        try FileManager.default.moveItem(at: away, to: chosen)
        XCTAssertEqual(store.gatherBackups(), 1)
        XCTAssertEqual(names(p.backupDir), [])
        XCTAssertEqual(names(chosen), [made, passwordName].sorted())
    }

    /// The backups made in the standard folder while the chosen one was away are gathered when
    /// the app starts, too (backups may be off, and Settings never opened).
    func testGatheredAtTheStart() throws {
        let dir = tempDir()
        let p = paths(dir)
        let store = try storeWithServer(p)
        let chosen = dir.appendingPathComponent("disk")
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        try store.setBackupFolder(chosen)
        let away = dir.appendingPathComponent("unplugged")
        try FileManager.default.moveItem(at: chosen, to: away)
        let made = try store.backup(label: "auto").lastPathComponent
        try FileManager.default.moveItem(at: away, to: chosen)
        XCTAssertEqual(try VaultStore(paths: p, computerName: "Mac-1").open(), .unlocked)
        XCTAssertEqual(names(p.backupDir), [])
        XCTAssertEqual(names(chosen), [made, passwordName].sorted())
    }

    /// A change of the password reaches the backups in the chosen folder; restoring a backup
    /// made before the folder was chosen does not put the folder back.
    func testPasswordAndRestoreWithAChosenFolder() throws {
        let dir = tempDir()
        let p = paths(dir)
        let store = try storeWithServer(p)
        let early = try store.backup(label: "manual").lastPathComponent
        let chosen = dir.appendingPathComponent("archive")
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        try store.setBackupFolder(chosen)
        try store.enableMasterPassword("master pass 1")
        XCTAssertEqual(others(chosen), [])
        XCTAssertEqual(try store.restoreBackup(early), .unlocked)
        XCTAssertTrue(store.isMasterPassword("master pass 1"))
        XCTAssertEqual(try store.decrypt(store.nodes[0].password!), "pw 1")
        XCTAssertEqual(store.chosenBackupDir?.path, chosen.path)
        XCTAssertEqual(try VaultFile.parse(Data(contentsOf: p.vault)).settings.string("backupFolder"), chosen.path)
        XCTAssertEqual(names(p.backupDir), [])
    }
}

/// A file of before 0.61 has no password: its key is in the key file. Opening it gives it a
/// default password, with every backup its keys open; the key files then go.
final class OldKeyFileTests: XCTestCase {
    func paths(_ dir: URL) -> VaultPaths {
        VaultPaths(documents: dir.appendingPathComponent("d"), support: dir.appendingPathComponent("s"))
    }

    /// A file without a password, as up to 0.60, with one server.
    func oldFile(password: String, key: Data) throws -> Data {
        var n = Node(kind: .ssh, name: "server", parentId: nil, order: 0)
        n.password = try VaultCrypto.encrypt(password, key: key)
        return VaultFile(kdf: nil, sentinel: try VaultCrypto.makeSentinel(key: key), nodes: [n], settings: Settings(), trust: nil).serialized()
    }

    func keyText(_ key: Data) -> Data { Data(key.base64EncodedString().utf8) }

    func keyFiles(_ p: VaultPaths) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: p.keyFile.deletingLastPathComponent().path)) ?? [])
            .filter { $0.hasPrefix("vault.key") }.sorted()
    }

    func testOldFileGetsADefaultPassword() throws {
        let p = paths(tempDir())
        let key = VaultCrypto.newKey()
        let earlier = VaultCrypto.newKey()
        try writeAtomic(try oldFile(password: "pw now", key: key), to: p.vault)
        try writeAtomic(keyText(key), to: p.keyFile)
        // An earlier key kept beside the key file, and a backup of each key.
        try writeAtomic(keyText(earlier), to: URL(fileURLWithPath: p.keyFile.path + ".20260101-000000"))
        let b1 = "Connections-2026-02-01T00-00-00-000Z-manual.orkestro"
        let b2 = "Connections-2026-01-01T00-00-00-000Z-manual.orkestro"
        try writeAtomic(try oldFile(password: "pw backup", key: key), to: p.backupDir.appendingPathComponent(b1))
        try writeAtomic(try oldFile(password: "pw earlier", key: earlier), to: p.backupDir.appendingPathComponent(b2))
        // Another Mac's old backup and a damaged file: nothing here opens them.
        let b3 = "Connections-2025-12-01T00-00-00-000Z-manual.orkestro"
        let foreignData = try oldFile(password: "x", key: VaultCrypto.newKey())
        try writeAtomic(foreignData, to: p.backupDir.appendingPathComponent(b3))
        let b4 = "Connections-2025-11-01T00-00-00-000Z-manual.orkestro"
        try Data("not json".utf8).write(to: p.backupDir.appendingPathComponent(b4))

        let store = VaultStore(paths: p, computerName: "Mac-1")
        XCTAssertEqual(try store.open(), .unlocked)
        XCTAssertNil(store.passwordError)
        XCTAssertTrue(store.hasMasterPassword)
        XCTAssertTrue(store.usesDefaultPassword)
        let pw = try XCTUnwrap(store.defaultPasswordText)
        XCTAssertTrue(DefaultPassword.looksGenerated(pw))
        XCTAssertTrue(store.settings.masterPassword)
        XCTAssertEqual(try store.decrypt(store.nodes[0].password!), "pw now")
        XCTAssertEqual(keyFiles(p), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: p.rememberedFile.path))
        XCTAssertEqual(try Data(contentsOf: p.backupDir.appendingPathComponent("Connections-password-Mac-1.txt")), Data(pw.utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: p.backupDir.path).filter { $0.hasSuffix(".tmp") }, [])

        func access(_ name: String) -> BackupInfo.Access? { store.listBackups(checkAccess: true).first { $0.name == name }?.access }
        XCTAssertEqual(access(b1), .key)
        XCTAssertEqual(access(b2), .key)
        XCTAssertEqual(access(b3), .otherKey)
        XCTAssertEqual(try Data(contentsOf: p.backupDir.appendingPathComponent(b3)), foreignData)
        XCTAssertEqual(access(b4), .damaged)

        // A new start, also without this Mac's copy of the key; the backups restore.
        try FileManager.default.removeItem(at: p.rememberedFile)
        let again = VaultStore(paths: p, computerName: "Mac-1")
        XCTAssertEqual(try again.open(), .unlocked)
        XCTAssertEqual(again.defaultPasswordText, pw)
        XCTAssertEqual(try again.decrypt(again.nodes[0].password!), "pw now")
        XCTAssertEqual(try again.restoreBackup(b2), .unlocked)
        XCTAssertEqual(try again.decrypt(again.nodes[0].password!), "pw earlier")
        XCTAssertEqual(try again.restoreBackup(b1), .unlocked)
        XCTAssertEqual(try again.decrypt(again.nodes[0].password!), "pw backup")
        XCTAssertTrue(again.isMasterPassword(pw))
    }

    /// The key file holds another key, the file's own key is kept beside it (the connections
    /// file was put back by hand): it is found, and the file gets its password.
    func testOpenFindsAKeptKey() throws {
        let p = paths(tempDir())
        let key = VaultCrypto.newKey()
        try writeAtomic(try oldFile(password: "pw 1", key: key), to: p.vault)
        try writeAtomic(keyText(VaultCrypto.newKey()), to: p.keyFile)
        try writeAtomic(keyText(key), to: URL(fileURLWithPath: p.keyFile.path + ".20260101-000000"))
        let store = VaultStore(paths: p, computerName: "Mac-1")
        XCTAssertEqual(try store.open(), .unlocked)
        XCTAssertEqual(try store.decrypt(store.nodes[0].password!), "pw 1")
        XCTAssertTrue(store.usesDefaultPassword)
        XCTAssertEqual(keyFiles(p), [])
    }

    /// No key for an old file: it is not opened, and nothing is changed.
    func testOldFileWithoutItsKey() throws {
        let p = paths(tempDir())
        let data = try oldFile(password: "pw 1", key: VaultCrypto.newKey())
        try writeAtomic(data, to: p.vault)
        XCTAssertThrowsError(try VaultStore(paths: p, computerName: "Mac-1").open()) { XCTAssertEqual($0 as? VaultError, .noKey) }
        XCTAssertEqual(try Data(contentsOf: p.vault), data)
    }

    /// An old backup whose key is still here restores into a file with a password, which keeps
    /// its password.
    func testOldBackupRestores() throws {
        let p = paths(tempDir())
        let store = VaultStore(paths: p, computerName: "Mac-1")
        try store.open()
        let pw = try XCTUnwrap(store.defaultPasswordText)
        let key = VaultCrypto.newKey()
        try writeAtomic(keyText(key), to: p.keyFile)
        let name = "Connections-2026-02-01T00-00-00-000Z-manual.orkestro"
        try writeAtomic(try oldFile(password: "old pw", key: key), to: p.backupDir.appendingPathComponent(name))
        XCTAssertEqual(store.listBackups(checkAccess: true).first { $0.name == name }?.access, .key)
        XCTAssertEqual(try store.restoreBackup(name), .unlocked)
        XCTAssertEqual(try store.decrypt(store.nodes[0].password!), "old pw")
        XCTAssertTrue(store.usesDefaultPassword)
        XCTAssertTrue(store.isMasterPassword(pw))
        XCTAssertEqual(try VaultStore(paths: p, computerName: "Mac-1").open(), .unlocked)
    }
}

/// A VPN that cannot come up (no internet): the app must not keep dialling it.
final class VpnWithoutNetworkTests: XCTestCase {
    /// System stand-in whose VPN never connects: start leaves it "connecting" (or, with
    /// `givesUp`, back at "disconnected" after one look), stop puts it back.
    final class DeadOps: VpnOps, @unchecked Sendable {
        let lock = NSLock()
        var state: VpnState = .disconnected
        var started = 0
        var stopped = 0
        var looks = 0
        var network = true
        var givesUp = false

        private func with<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
        var counts: (started: Int, stopped: Int) { with { (started, stopped) } }

        func list() async throws -> [VpnService] { with { [VpnService(id: "A", name: "A", type: "IPSec", state: state)] } }
        func status(_ v: VpnService) async -> VpnState {
            with {
                looks += 1
                if givesUp, state == .connecting, looks > 3 { state = .disconnected }
                return state
            }
        }
        func start(_ v: VpnService) async throws { with { started += 1; looks = 0; state = .connecting } }
        func stop(_ v: VpnService) async { with { stopped += 1; state = .disconnected } }
        func routeInterface(_ host: String) async -> String? { "en0" }
        func confirmSwitch(name: String, other: String, sessions: Int) async -> Bool { true }
        func log(_ line: String) {}
        func online() async -> Bool { with { network } }
    }

    func engine(_ ops: DeadOps, connect: TimeInterval = 0.4) async -> VpnEngine {
        let e = VpnEngine(ops: ops)
        await e.setTiming(connect: connect, statusPoll: 0.01, routeWait: 0.05, routePoll: 0.01)
        return e
    }

    /// No network at all: said at once, the VPN is not started.
    func testNoNetworkDoesNotDial() async {
        let ops = DeadOps()
        ops.network = false
        let e = await engine(ops, connect: 5)
        let start = Date()
        let r = await e.ensure("A", session: "s1", host: "h", settings: VpnSettings(), company: ["A"])
        XCTAssertEqual(r.error, L.t("vpn.offline", "A"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        XCTAssertEqual(ops.counts.started, 0)
    }

    /// Five tabs of one VPN that does not come up: one dial, and all five get its error —
    /// not five dials one after another.
    func testTabsOfOneVpnShareOneDial() async {
        let ops = DeadOps()
        let e = await engine(ops)
        let start = Date()
        let results = await withTaskGroup(of: VpnReady.self) { group -> [VpnReady] in
            for i in 1...5 {
                group.addTask { await e.ensure("A", session: "s\(i)", host: "h", settings: VpnSettings(), company: ["A"]) }
            }
            var all: [VpnReady] = []
            for await r in group { all.append(r) }
            return all
        }
        XCTAssertEqual(results.map(\.error), Array(repeating: L.t("vpn.timeout", "A", 0), count: 5))
        XCTAssertEqual(ops.counts.started, 1)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
        // A request made after that failure dials again.
        _ = await e.ensure("A", session: "later", host: "h", settings: VpnSettings(), company: ["A"])
        XCTAssertEqual(ops.counts.started, 2)
    }

    /// The tab is closed while its VPN is being dialled: the dialling stops at once; and a
    /// request whose tab was closed while it waited in the line does not dial at all.
    func testCancelledRequestsStopAndDoNotDial() async {
        let ops = DeadOps()
        let e = await engine(ops, connect: 5)
        let start = Date()
        async let first = e.ensure("A", session: "s1", host: "h", settings: VpnSettings(), company: ["A"])
        try? await Task.sleep(nanoseconds: 100_000_000)
        async let second = e.ensure("A", session: "s2", host: "h", settings: VpnSettings(), company: ["A"])
        try? await Task.sleep(nanoseconds: 100_000_000)
        // Both tabs are closed: the second while it waits, the first while it dials.
        await e.release("s2", settings: VpnSettings())
        await e.release("s1", settings: VpnSettings())
        let (a, b) = await (first, second)
        XCTAssertEqual(a.error, L.t("vpn.canceled"))
        XCTAssertEqual(b.error, L.t("vpn.canceled"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertEqual(ops.counts.started, 1)
        XCTAssertEqual(ops.counts.stopped, 1)
    }

    /// macOS gives the dialling up before the timeout: the error comes then, not at the timeout.
    func testGivenUpDialEndsEarly() async {
        let ops = DeadOps()
        ops.givesUp = true
        let e = await engine(ops, connect: 5)
        let start = Date()
        let r = await e.ensure("A", session: "s1", host: "h", settings: VpnSettings(), company: ["A"])
        XCTAssertEqual(r.error, L.t("vpn.didNotConnect", "A"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }
}

/// Before the app asks for a username and password it sees that the address answers.
final class ReachableTests: XCTestCase {
    func testAnAddressThatAnswersAndOnesThatDoNot() throws {
        // A port nothing listens on (a socket bound to it, not listening): refused at once.
        let fd = socket(AF_INET, sockStream, 0)
        defer { _ = close(fd) }
        var addr = FreezableRelay.loopback(0)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        var got = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &got) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(named, 0)
        let port = Int(UInt16(bigEndian: got.sin_port))
        let start = Date()
        XCTAssertThrowsError(try checkReachable(host: "127.0.0.1", port: port, timeout: 5)) {
            XCTAssertEqual($0 as? SshError, .refused("127.0.0.1"))
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        // A name that does not exist.
        XCTAssertThrowsError(try checkReachable(host: "no-such-host.invalid", port: 22, timeout: 5)) {
            XCTAssertEqual($0 as? SshError, .resolve("no-such-host.invalid"))
        }
        // The test server answers.
        guard let ssh = ProcessInfo.processInfo.environment["ORKX_SSH_PORT"].flatMap(Int.init) else { throw XCTSkip("no test sshd") }
        XCTAssertNoThrow(try checkReachable(host: "127.0.0.1", port: ssh, timeout: 5))
    }
}

final class TreeDragLockTests: XCTestCase {
    /// Out of the box the tree can be rearranged with the mouse; the lock is a setting.
    func testLockIsOffByDefaultAndKeptInSettings() {
        var s = Settings()
        XCTAssertFalse(s.treeDragLock)
        s.set("treeDragLock", true)
        XCTAssertTrue(s.treeDragLock)
        // A connections file saved before the setting existed gets it switched off.
        XCTAssertFalse(Settings.merged([:]).treeDragLock)
    }

    /// One attempt is a slip of the mouse; the second within half a minute brings the notice.
    func testTheSecondAttemptTells() {
        var a = DragAttempts()
        let t = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertFalse(a.refused(at: t))
        XCTAssertTrue(a.refused(at: t + 30))
        // Told: two more are needed.
        XCTAssertFalse(a.refused(at: t + 31))
        XCTAssertFalse(a.refused(at: t + 62))
        XCTAssertTrue(a.refused(at: t + 65))
    }

    /// As it has been since 1.2-beta6, also for a file saved before the setting existed.
    func testIconOpensThePropertiesByDefault() {
        XCTAssertTrue(Settings().bool("iconOpensProperties"))
        XCTAssertTrue(Settings.merged([:]).bool("iconOpensProperties"))
    }
}

final class HelperSandboxTests: XCTestCase {
    func testFoldersHiddenFromTheRdpHelper() {
        let home = URL(fileURLWithPath: "/Users/testuser")
        // The app's folders and Orkestro Classic's.
        XCTAssertEqual(VaultPaths.privateFolders(home: home), [
            "/Users/testuser/Documents/Orkestro",
            "/Users/testuser/Library/Application Support/Orkestro",
            "/Users/testuser/Documents/Orkestro Classic",
            "/Users/testuser/Library/Application Support/Orkestro Classic",
        ])
    }
}

/// Files copied on the Mac are copied into the clipboard folder for the sandboxed RDP helper.
final class ClipboardStageTests: XCTestCase {
    func testCopiesKeepNamesAndFilesFromAServerArePassedAsTheyAre() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("orkx-stage-" + UUID().uuidString)
        defer { try? fm.removeItem(at: base) }
        let root = base.appendingPathComponent("clipboard")
        let a = base.appendingPathComponent("a")
        let b = base.appendingPathComponent("b")
        try fm.createDirectory(at: a.appendingPathComponent("project/sub"), withIntermediateDirectories: true)
        try fm.createDirectory(at: b, withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("from-server"), withIntermediateDirectories: true)
        try Data("one".utf8).write(to: a.appendingPathComponent("report.txt"))
        try Data("two".utf8).write(to: b.appendingPathComponent("report.txt"))
        try Data("deep".utf8).write(to: a.appendingPathComponent("project/sub/notes.txt"))
        let sent = root.appendingPathComponent("from-server/setup.ps1")
        try Data("script".utf8).write(to: sent)

        let urls = [a.appendingPathComponent("report.txt"), b.appendingPathComponent("report.txt"),
                    a.appendingPathComponent("project"), sent, base.appendingPathComponent("missing.txt")]
        let r = ClipboardStage.stage(urls, in: root, id: "t")
        let dir = try XCTUnwrap(r.dir)
        XCTAssertEqual(dir.lastPathComponent, "out-t")
        XCTAssertEqual(r.paths, [
            dir.appendingPathComponent("0/report.txt").path,
            dir.appendingPathComponent("1/report.txt").path,
            dir.appendingPathComponent("2/project").path,
            sent.path,
        ])
        XCTAssertEqual(try String(contentsOfFile: r.paths[0], encoding: .utf8), "one")
        XCTAssertEqual(try String(contentsOfFile: r.paths[1], encoding: .utf8), "two")
        XCTAssertEqual(try String(contentsOfFile: r.paths[2] + "/sub/notes.txt", encoding: .utf8), "deep")
        // Every path the helper gets lies in the clipboard folder; the originals are untouched.
        for p in r.paths { XCTAssertTrue(ClipboardStage.isInside(URL(fileURLWithPath: p), root), p) }
        XCTAssertTrue(fm.fileExists(atPath: a.appendingPathComponent("report.txt").path))
        XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent("4").path))
    }

    func testNothingToCopyMakesNoFolder() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("orkx-stage-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let r = ClipboardStage.stage([root.appendingPathComponent("../nowhere/x.txt")], in: root, id: "t")
        XCTAssertNil(r.dir)
        XCTAssertEqual(r.paths, [])
        XCTAssertFalse(ClipboardStage.isInside(URL(fileURLWithPath: root.path + "-other/x"), root))
    }
}

/// A TCP relay to the test sshd that can stop passing bytes while keeping both connections
/// open: to the client the server then looks as after a VPN went down — nothing is refused,
/// nothing answers.
final class FreezableRelay: @unchecked Sendable {
    let port: Int
    private let listener: Int32
    private let target: Int
    private let frozen = Locked(false)
    private let stopped = Locked(false)

    init?(to target: Int) {
        self.target = target
        let fd = socket(AF_INET, sockStream, 0)
        listener = fd
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = Self.loopback(0)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        var got = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &got) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        port = Int(UInt16(bigEndian: got.sin_port))
        guard fd >= 0, bound == 0, named == 0, listen(fd, 8) == 0 else { return nil }
        Thread.detachNewThread { [self] in acceptLoop() }
    }

    static func loopback(_ port: Int) -> sockaddr_in {
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = in_port_t(port).bigEndian
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        return a
    }

    func freeze() { frozen.mutate { $0 = true } }

    func stop() {
        stopped.mutate { $0 = true }
        shutdown(listener, Int32(SHUT_RDWR))
    }

    private func acceptLoop() {
        while !stopped.value {
            let client = accept(listener, nil, nil)
            guard client >= 0 else { return }
            let server = socket(AF_INET, sockStream, 0)
            var addr = Self.loopback(target)
            let ok = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(server, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard ok == 0 else { continue }
            Thread.detachNewThread { [self] in pump(client, server) }
        }
    }

    private func pump(_ a: Int32, _ b: Int32) {
        var buf = [UInt8](repeating: 0, count: 65536)
        while !stopped.value {
            // Frozen: the bytes stay where they are, the connections stay open.
            if frozen.value {
                usleep(20000)
                continue
            }
            var fds = [pollfd(fd: a, events: Int16(POLLIN), revents: 0), pollfd(fd: b, events: Int16(POLLIN), revents: 0)]
            guard poll(&fds, 2, 20) >= 0 else { return }
            for (from, to) in [(a, b), (b, a)] {
                let i = from == a ? 0 : 1
                guard fds[i].revents != 0, !frozen.value else { continue }
                let n = recv(from, &buf, buf.count, 0)
                if n <= 0 { return }
                var sent = 0
                while sent < n {
                    let w = buf.withUnsafeBytes { send(to, $0.baseAddress! + sent, n - sent, Self.noSignal) }
                    if w <= 0 { return }
                    sent += w
                }
            }
        }
    }

    #if canImport(Glibc)
    static let noSignal = Int32(MSG_NOSIGNAL)
    #else
    static let noSignal: Int32 = 0
    #endif
}

/// A server that stops answering (the VPN went down while the Mac slept): closing the file tab
/// must not wait for it.
final class DeadServerTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let user = "orktest"
    let password = "Test pass 1"

    func connectThroughRelay() async throws -> (SftpBackend, FreezableRelay) {
        guard let port = env["ORKX_SSH_PORT"].flatMap(Int.init) else { throw XCTSkip("no test sshd") }
        let relay = try XCTUnwrap(FreezableRelay(to: port))
        let b = try await SftpBackend.connect(.init(host: "127.0.0.1", port: relay.port, user: user, password: password)) { _ in true }
        _ = try b.list(try b.home())
        return (b, relay)
    }

    func testClosingAnIdleSftpTabDoesNotWaitForADeadServer() async throws {
        let (b, relay) = try await connectThroughRelay()
        defer { relay.stop() }
        relay.freeze()
        let start = Date()
        b.close()
        let took = Date().timeIntervalSince(start)
        print("close of an idle SFTP connection to a dead server took \(took) s")
        XCTAssertLessThan(took, 3)
        // The test process must not end while the sessions are still being freed in the
        // background (that crashed in the libraries' clean-up at exit).
        XCTAssertTrue(b.waitFreed(timeout: 10))
    }

    func testClosingAnSftpTabWithARequestInFlightDoesNotWait() async throws {
        let (b, relay) = try await connectThroughRelay()
        defer { relay.stop() }
        relay.freeze()
        let returned = expectation(description: "the request in flight ended")
        Thread.detachNewThread {
            _ = try? b.list("/")
            returned.fulfill()
        }
        usleep(500_000)
        let start = Date()
        b.close()
        let took = Date().timeIntervalSince(start)
        print("close of an SFTP connection with a request in flight took \(took) s")
        XCTAssertLessThan(took, 3)
        await fulfillment(of: [returned], timeout: 5)
        XCTAssertTrue(b.waitFreed(timeout: 10))
    }
}

final class TabColorsTests: XCTestCase {
    private let head = #"{"app":"orkestro","schema":2,"sentinel":{"ct":"a","iv":"b","tag":"c"},"nodes":[],"#

    func testNewFile() {
        let s = Settings()
        XCTAssertEqual(s.string("tabStyle"), "flat")
        XCTAssertEqual(s.string("tabSize"), "compact")
        XCTAssertNil(s.raw["toolbarIconSize"])
        XCTAssertEqual(s.int("iconColor"), 0)
        XCTAssertEqual(s.toolbar, ["settings", "collapse", "properties", "copy-user", "copy-pass"])
        XCTAssertFalse(s.bool("treeDragLock"))
        XCTAssertEqual(TabColors.setName(in: s), "macos")
        XCTAssertEqual(TabColors.pageSetName(in: s), "menu")
        XCTAssertEqual(TabColors.current(s), TabColors(strip: "#E8E8E8", active: "#FFFFFF", page: "#F7F7F7"))
    }

    func testSetsGoFromTheLightestStripToTheDarkest() {
        XCTAssertEqual(TabColors.sets, ["white", "menu", "finder", "lightGrey", "macos", "blue"])
        let strips = TabColors.sets.map { TabColors.of(set: $0).strip }
        XCTAssertEqual(strips, ["#FFFFFF", "#F7F7F7", "#F1F2F2", "#ECECEC", "#E8E8E8", "#DCE7FA"])
        for set in TabColors.sets { XCTAssertEqual(TabColors.of(set: set).active, "#FFFFFF", set) }
        XCTAssertEqual(TabColors.of(set: "no such set"), TabColors.of(set: TabColors.defaultSet))
    }

    /// "blue" (1.3) brings its own hover and lines; the greys keep the usual ones. It is not
    /// among the background's colours.
    func testBlueIsForTheTabsOnly() {
        var s = Settings()
        s.set("tabColors", "blue")
        XCTAssertEqual(TabColors.current(s), TabColors(strip: "#DCE7FA", active: "#FFFFFF", page: "#F7F7F7",
                                                       hover: "#CDDCF6", line: "#B9C9E6"))
        XCTAssertEqual(TabColors.pageSets, TabColors.sets.filter { $0 != "blue" })
        s.set("pageColors", "blue")
        XCTAssertEqual(TabColors.pageSetName(in: s), "menu")
        for set in TabColors.pageSets {
            XCTAssertNil(TabColors.of(set: set).hover, set)
            XCTAssertNil(TabColors.of(set: set).line, set)
        }
    }

    /// Tabs → Colors gives the strip whatever the style (0.85); Background → Color gives the
    /// screens, whatever the style and size (0.81); a saved "custom" (gone in 0.89) is the default.
    func testColoursByStyle() {
        var s = Settings()
        s.set("tabColors", "lightGrey")
        s.set("pageColors", "white")
        let c = TabColors.current(s)
        XCTAssertEqual(c.strip, "#ECECEC")
        XCTAssertEqual(c.page, "#FFFFFF")
        s.set("tabStyle", "rounded")
        s.set("tabSize", "normal")
        XCTAssertEqual(TabColors.current(s), c)
        XCTAssertEqual(TabColors.activeOutline, "#C7C7CC")
        s.set("tabColors", "custom")
        s.set("pageColors", "custom")
        XCTAssertEqual(TabColors.current(s), TabColors(strip: "#E8E8E8", active: "#FFFFFF", page: "#F7F7F7"))
    }

    /// A file saved before 0.80 with "square" (the flat look) gets "flat" once; a "square"
    /// chosen afterwards stays.
    func testSquareBecomesFlatOnce() throws {
        let old = try VaultFile.parse(Data((head + #""settings":{"tabStyle":"square","defaultsVersion":1,"tabStyleNormal":"rounded"}}"#).utf8))
        XCTAssertEqual(old.settings.string("tabStyle"), "flat")
        XCTAssertEqual(old.settings.int("defaultsVersion"), 2)
        XCTAssertNil(old.settings.raw["tabStyleNormal"])
        var chosen = old
        chosen.settings.set("tabStyle", "square")
        let again = try VaultFile.parse(chosen.serialized())
        XCTAssertEqual(again.settings.string("tabStyle"), "square")
        let rounded = try VaultFile.parse(Data((head + #""settings":{"tabStyle":"rounded"}}"#).utf8))
        XCTAssertEqual(rounded.settings.string("tabStyle"), "rounded")
    }

    /// Sets that are gone: 0.72's "grey" is "macos"; 0.75 – 0.79's "finderCompact" is "finder";
    /// the rest ("custom" since 0.89) are the default, "macos".
    func testGoneSetsAreMigrated() throws {
        for (saved, now) in [("grey", "macos"), ("finderCompact", "finder"), ("system", "macos"), ("accent", "macos"),
                             ("lightGrey", "lightGrey"), ("custom", "macos"), ("white", "white"), ("blue", "blue")] {
            let f = try VaultFile.parse(Data((head + #""settings":{"tabColors":"\#(saved)"}}"#).utf8))
            XCTAssertEqual(f.settings.string("tabColors"), now, saved)
        }
    }

    func testEveryNameExists() {
        for set in TabColors.sets {
            XCTAssertNotNil(L.en["settings.tabColorSets.\(set)"], set)
            XCTAssertNotNil(L.ru["settings.tabColorSets.\(set)"], set)
        }
        for style in TabColors.styles {
            XCTAssertNotNil(L.en["settings.tabStyles.\(style)"], style)
            XCTAssertNotNil(L.ru["settings.tabStyles.\(style)"], style)
        }
    }
}

/// The tab strip's widths: the longest give way first (the owner's variant V).
final class TabFitTests: XCTestCase {
    private func near(_ a: [Double], _ b: [Double], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.count, b.count, file: file, line: line)
        for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: 0.01, file: file, line: line) }
    }

    func testAllFitAsTheyAre() {
        // Not rounded: a name that fits is never cut (0.87 rounded down and cut names).
        near(TabFit.widths(ideal: [80.5, 120.5], least: [40, 40], room: 500), [80.5, 120.5])
        near(TabFit.widths(ideal: [80.5, 120.5], least: [40, 40], room: 201), [80.5, 120.5])
    }

    func testTheLongestGiveWayFirst() {
        // 50 + m + 120 = 300 → the longest comes down to 130; the others are whole.
        near(TabFit.widths(ideal: [50, 200, 120], least: [40, 40, 40], room: 300), [50, 130, 120])
        // Down to the next one: both long ones at one mark.
        near(TabFit.widths(ideal: [50, 200, 120], least: [40, 40, 40], room: 250), [50, 100, 100])
        // The mark reaches the short one: all of one width.
        near(TabFit.widths(ideal: [50, 200, 120], least: [40, 40, 40], room: 135), [45, 45, 45])
    }

    func testNoNarrowerThanTheIcon() {
        // Even the least widths don't fit: they stay, and the strip scrolls.
        near(TabFit.widths(ideal: [50, 200, 120], least: [40, 40, 40], room: 100), [40, 40, 40])
        // A tab narrower than "least" keeps its own width.
        near(TabFit.widths(ideal: [30, 200], least: [40, 40], room: 100), [30, 70])
    }
}

// "Open Documentation": the notes file of a server is found by its password, then its address.
// Every name, address and password here is made up.
final class DocSearchTests: XCTestCase {
    private func write(_ text: String, _ name: String, in dir: URL, as encoding: String.Encoding = .utf8) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.data(using: encoding)!.write(to: url)
        return url
    }
    private func names(_ f: DocSearch.Found?) -> [String] { (f?.files ?? []).map(\.lastPathComponent) }

    func testFoundByPasswordWithSpecialCharacters() throws {
        let dir = tempDir()
        let pw = "Ab#12@x$%\\\"* q"
        _ = try write("Server alpha\nIP 10.0.0.5\nlogin admin\npass \(pw)\n", "alpha.txt", in: dir)
        _ = try write("Server beta\nIP 10.0.0.6\npass Ab#12@x\n", "sub/beta.txt", in: dir)
        let r = DocSearch.find(password: pw, address: "10.0.0.5", folders: [dir])
        XCTAssertEqual(names(r), ["alpha.txt"])
        XCTAssertEqual(r?.by, .password)
        // A subfolder is searched too; the address is not needed while one file holds the password.
        XCTAssertEqual(Set(names(DocSearch.find(password: "Ab#12@x", address: "", folders: [dir]))), ["alpha.txt", "beta.txt"])
    }

    func testSeveralFilesWithThePasswordAreNarrowedByTheAddress() throws {
        let dir = tempDir()
        _ = try write("10.0.0.1 pass Same#Pass1", "one.txt", in: dir)
        _ = try write("10.0.0.15 pass Same#Pass1", "fifteen.txt", in: dir)
        _ = try write("no address, pass Same#Pass1", "third.txt", in: dir)
        // 10.0.0.1 is not a part of 10.0.0.15.
        XCTAssertEqual(names(DocSearch.find(password: "Same#Pass1", address: "10.0.0.1", folders: [dir])), ["one.txt"])
        // The address is in none of them: the choice is among all.
        XCTAssertEqual(Set(names(DocSearch.find(password: "Same#Pass1", address: "10.0.0.9", folders: [dir]))),
                       ["fifteen.txt", "one.txt", "third.txt"])
        // Several: the file changed last comes first; a folder inside another is walked once.
        let fm = FileManager.default
        for (name, age) in [("one.txt", 300.0), ("fifteen.txt", 100.0), ("third.txt", 200.0)] {
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: dir.appendingPathComponent(name).path)
        }
        let sub = dir.appendingPathComponent("sub")
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        XCTAssertEqual(names(DocSearch.find(password: "Same#Pass1", address: "", folders: [sub, dir, dir])),
                       ["fifteen.txt", "third.txt", "one.txt"])
    }

    func testAddressWhenThereIsNoPasswordOrItIsNotFound() throws {
        let dir = tempDir()
        _ = try write("host: SRV1.Example.test\n", "srv1.txt", in: dir, as: .utf16)
        _ = try write("host: srv10.example.test, 192.0.2.7;\n", "srv10.txt", in: dir)
        let r = DocSearch.find(password: nil, address: "srv1.example.test", folders: [dir])
        XCTAssertEqual(names(r), ["srv1.txt"])
        XCTAssertEqual(r?.by, .address)
        XCTAssertEqual(names(DocSearch.find(password: "NotInAnyFile#1", address: "192.0.2.7", folders: [dir])), ["srv10.txt"])
        XCTAssertNil(DocSearch.find(password: "NotInAnyFile#1", address: "192.0.2.70", folders: [dir]))
        XCTAssertNil(DocSearch.find(password: "", address: "", folders: [dir]))
        XCTAssertNil(DocSearch.find(password: "x", address: "y", folders: []))
    }

    func testEncodingsSeveralFoldersAndFilesLeftOut() throws {
        let a = tempDir(), b = tempDir()
        let pw = "Пароль#7ё"
        _ = try write("сервер\r\nпароль \(pw)\r\n", "utf16.txt", in: a, as: .utf16)
        _ = try write("pass \(pw)", "utf16le.md", in: a, as: .utf16LittleEndian)
        _ = try write("pass \(pw)", "utf8", in: b)
        var cp = Array("pass ".utf8)
        cp += try XCTUnwrap(DocSearch.windows1251(pw))
        try Data(cp).write(to: b.appendingPathComponent("cp1251.conf"))
        // Not text: zero bytes. Hidden. Too large.
        try (Data([0, 1, 2, 0, 0, 3]) + Data(pw.utf8)).write(to: b.appendingPathComponent("binary.dat"))
        // Not read at all: a type that is no text.
        _ = try write("pass \(pw)", "scan.PDF", in: b)
        _ = try write("pass \(pw)", ".hidden.txt", in: b)
        var big = Data(count: 0)
        big.append(Data(repeating: 0x20, count: DocSearch.maxFileSize))
        big.append(Data(pw.utf8))
        try big.write(to: b.appendingPathComponent("big.txt"))
        // The same folder twice, and a folder that is not there.
        let r = DocSearch.find(password: pw, address: "", folders: [a, b, a, b.appendingPathComponent("missing")])
        XCTAssertEqual(Set(names(r)), ["utf16.txt", "utf16le.md", "utf8", "cp1251.conf"])
        XCTAssertEqual(r?.files.count, 4)
        let report = DocSearch.search(password: pw, address: "", folders: [a, b])
        XCTAssertEqual(report.files, 4)
        // Every file met, but the hidden one: four texts, the binary, the PDF, the large one.
        XCTAssertEqual(report.seen, 7)
        XCTAssertEqual(report.notDownloaded, 0)
        XCTAssertGreaterThan(report.bytes, 0)
        XCTAssertNil(DocSearch.windows1251("密"))
    }

    func testAddressInThePathAndTheSamePasswordOfSeveralServers() throws {
        let dir = tempDir()
        // One password written down for several servers; the server's own notes lie in a folder
        // named by its address and do not hold the password.
        _ = try write("pass Shared#Pw9", "Acme 10.0.0.20/Config.txt", in: dir)
        _ = try write("domain admin, pass Shared#Pw9", "Admins/domain.txt", in: dir)
        _ = try write("roles: terminal", "Acme 10.0.0.30/Config.txt", in: dir)
        _ = try write("roles: gateway", "Acme 10.0.0.3/Config.txt", in: dir)
        _ = try write("see also 10.0.0.30", "Notes/other.txt", in: dir)
        let r = try XCTUnwrap(DocSearch.find(password: "Shared#Pw9", address: "10.0.0.30", folders: [dir]))
        XCTAssertEqual(r.by, .password)
        // The password alone first, then the address (in the path, in the text; not 10.0.0.3).
        XCTAssertEqual(Set(r.matches.prefix(2).map { $0.url.deletingLastPathComponent().lastPathComponent }), ["Acme 10.0.0.20", "Admins"])
        XCTAssertTrue(r.matches.prefix(2).allSatisfy { $0.password && !$0.address })
        XCTAssertEqual(Set(r.matches.dropFirst(2).map { $0.url.deletingLastPathComponent().lastPathComponent }), ["Acme 10.0.0.30", "Notes"])
        XCTAssertTrue(r.matches.dropFirst(2).allSatisfy { $0.address && !$0.password })
        XCTAssertEqual(r.matches.count, 4)
        // The address of one of the files with the password: that file alone.
        let one = try XCTUnwrap(DocSearch.find(password: "Shared#Pw9", address: "10.0.0.20", folders: [dir]))
        XCTAssertEqual(one.matches, [DocSearch.Match(url: one.files[0], password: true, address: true)])
        XCTAssertEqual(one.files[0].deletingLastPathComponent().lastPathComponent, "Acme 10.0.0.20")
        // One file with the password, about another server, and files with the address: not
        // opened at once — a list, the password first.
        _ = try write("pass Lone#Pw3", "Acme 10.0.0.40/Config.txt", in: dir)
        let lone = try XCTUnwrap(DocSearch.find(password: "Lone#Pw3", address: "10.0.0.30", folders: [dir]))
        XCTAssertEqual(lone.matches.count, 3)
        XCTAssertEqual(lone.matches[0].url.deletingLastPathComponent().lastPathComponent, "Acme 10.0.0.40")
        XCTAssertTrue(lone.matches[0].password && !lone.matches[0].address)
        XCTAssertTrue(lone.matches.dropFirst().allSatisfy { $0.address && !$0.password })
        // Its own address, or no file with the address: that file alone.
        XCTAssertEqual(DocSearch.find(password: "Lone#Pw3", address: "10.0.0.40", folders: [dir])?.matches.count, 1)
        XCTAssertEqual(DocSearch.find(password: "Lone#Pw3", address: "10.0.0.99", folders: [dir])?.matches.count, 1)
        // No password: by the path alone.
        XCTAssertEqual(DocSearch.find(password: nil, address: "10.0.0.3", folders: [dir])?.files.map { $0.deletingLastPathComponent().lastPathComponent },
                       ["Acme 10.0.0.3"])
        // Packages are not entered, types are told in any case of letters.
        _ = try write("pass Shared#Pw9 10.0.0.77", "Tool.app/Contents/readme.txt", in: dir)
        XCTAssertNil(DocSearch.find(password: nil, address: "10.0.0.77", folders: [dir]))
        XCTAssertEqual(DocSearch.fileType("Notes.TXT"), "txt")
        XCTAssertEqual(DocSearch.fileType(".profile"), "")
        XCTAssertEqual(DocSearch.fileType("Makefile"), "")
    }

    func testManyFilesOnAllCores() throws {
        let dir = tempDir()
        for i in 0..<300 { _ = try write("server \(i)\nIP 10.0.\(i / 250).\(i % 250)\npass Pw#\(i)!x\n", "s\(i).txt", in: dir) }
        XCTAssertEqual(names(DocSearch.find(password: "Pw#217!x", address: "", folders: [dir])), ["s217.txt"])
        XCTAssertEqual(names(DocSearch.find(password: nil, address: "10.0.1.7", folders: [dir])), ["s257.txt"])
        // A password that is the start of others: narrowed by the address.
        XCTAssertEqual(names(DocSearch.find(password: "Pw#21", address: "10.0.0.21", folders: [dir])), ["s21.txt"])
        let report = DocSearch.search(password: "Pw#0!x", address: "", folders: [dir])
        XCTAssertEqual(report.files, 300)
        XCTAssertEqual(report.found?.files.count, 1)
    }

    func testOnlyTheChosenTypes() throws {
        let dir = tempDir()
        for name in ["a.txt", "b.MD", "c.conf", "d.log", "e", "f.rtf"] { _ = try write("pass Types#Pw1", name, in: dir) }
        XCTAssertEqual(Set(names(DocSearch.find(password: "Types#Pw1", address: "", folders: [dir], types: ["txt", "md"]))), ["a.txt", "b.MD"])
        XCTAssertEqual(names(DocSearch.find(password: "Types#Pw1", address: "", folders: [dir], types: ["rtf"])), ["f.rtf"])
        // None: every text file.
        XCTAssertEqual(DocSearch.find(password: "Types#Pw1", address: "", folders: [dir])?.files.count, 6)
        let report = DocSearch.search(password: "Types#Pw1", address: "", folders: [dir], types: ["txt"])
        XCTAssertEqual(report.files, 1)
        XCTAssertEqual(report.seen, 6)
        // The setting as typed.
        XCTAssertEqual(DocSearch.types("txt, md"), ["txt", "md"])
        XCTAssertEqual(DocSearch.types(" *.TXT;.md  txt,,rtf "), ["txt", "md", "rtf"])
        XCTAssertEqual(DocSearch.types(""), [])
        XCTAssertEqual(DocSearch.types("*"), [])
        XCTAssertEqual(Settings.merged([:]).docsTypes, ["txt", "md"])
    }

    func testAddressToCopyHasThePortOnlyWhenItIsNotTheUsualOne() {
        var rdp = Node(kind: .rdp, name: "terminal", parentId: nil, order: 0)
        rdp.host = "10.0.0.5"
        XCTAssertEqual(rdp.addressToCopy, "10.0.0.5")
        rdp.port = 3390
        XCTAssertEqual(rdp.addressToCopy, "10.0.0.5:3390")
        var ssh = Node(kind: .ssh, name: "server", parentId: nil, order: 0)
        ssh.host = " srv1.example.test "
        XCTAssertEqual(ssh.addressToCopy, "srv1.example.test")
        ssh.port = 2222
        XCTAssertEqual(ssh.addressToCopy, "srv1.example.test:2222")
        ssh.host = "2001:db8::5"
        XCTAssertEqual(ssh.addressToCopy, "[2001:db8::5]:2222")
        ssh.port = 22
        XCTAssertEqual(ssh.addressToCopy, "2001:db8::5")
        // File connections: the usual port follows the kind of encryption.
        var ftp = Node(kind: .ftp, name: "files", parentId: nil, order: 0)
        ftp.host = "files.example.test"
        for (encryption, usual) in [(FtpEncryption.sftp, 22), (.explicit, 21), (.none, 21), (.implicit, 990)] {
            ftp.encryption = encryption
            ftp.port = usual
            XCTAssertEqual(ftp.addressToCopy, "files.example.test")
            ftp.port = 2121
            XCTAssertEqual(ftp.addressToCopy, "files.example.test:2121")
        }
        ftp.host = ""
        XCTAssertEqual(ftp.addressToCopy, "")
    }

    func testSettings() {
        var s = Settings.merged([:])
        XCTAssertFalse(s.docsEnabled)
        XCTAssertEqual(s.docsFolders, [])
        s.docsFolders = ["/tmp/a", "/tmp/b", "/tmp/a", ""]
        XCTAssertEqual(s.docsFolders, ["/tmp/a", "/tmp/b"])
    }
}
