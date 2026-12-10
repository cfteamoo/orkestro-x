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
        XCTAssertEqual(old.settings.int("defaultsVersion"), 1)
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
        let r = try Rdm.build(file, into: nodes, target: nil, encrypt: sec)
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

/// A file always has a password: the default one out of the box, or the user's own. A backup
/// opens with what opens the file itself.
final class MasterPasswordTests: XCTestCase {
    func paths(_ dir: URL) -> VaultPaths {
        VaultPaths(documents: dir.appendingPathComponent("d"), support: dir.appendingPathComponent("s"))
    }

    func storeWithServer(_ p: VaultPaths, password: String) throws -> VaultStore {
        let store = VaultStore(paths: p)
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

    /// Out of the box: the default password, no key file, and no question at a start — also
    /// when this Mac's copy of the key is gone, or the setting is off.
    func testNewFileHasTheDefaultPassword() throws {
        let p = paths(tempDir())
        let store = try storeWithServer(p, password: "pw 1")
        XCTAssertTrue(store.hasMasterPassword)
        XCTAssertTrue(store.usesDefaultPassword)
        XCTAssertFalse(store.hasOwnPassword)
        XCTAssertTrue(store.isMasterPassword(VaultStore.defaultPassword))
        XCTAssertFalse(exists(p.keyFile))
        XCTAssertTrue(exists(p.rememberedFile))
        XCTAssertEqual(store.remembered, .used)

        try FileManager.default.removeItem(at: p.rememberedFile)
        let again = VaultStore(paths: p)
        XCTAssertEqual(try again.open(), .unlocked)
        XCTAssertTrue(again.usesDefaultPassword)
        XCTAssertEqual(try again.decrypt(again.nodes[0].password!), "pw 1")
        XCTAssertTrue(exists(p.rememberedFile))

        try again.setRemember(false)
        XCTAssertFalse(exists(p.rememberedFile))
        let third = VaultStore(paths: p)
        XCTAssertEqual(try third.open(), .unlocked)
        XCTAssertTrue(third.usesDefaultPassword)
        XCTAssertEqual(third.remembered, .off)
        XCTAssertFalse(exists(p.rememberedFile))
    }

    /// The user's own password: this Mac remembers it; without the copy, or with a copy of
    /// another password, it is asked for and remembered again.
    func testOwnPasswordIsRemembered() throws {
        let p = paths(tempDir())
        let store = try storeWithServer(p, password: "pw 1")
        try store.enableMasterPassword("master pass 1")
        XCTAssertTrue(store.hasOwnPassword)
        XCTAssertFalse(store.usesDefaultPassword)
        XCTAssertFalse(store.isMasterPassword(VaultStore.defaultPassword))

        let again = VaultStore(paths: p)
        XCTAssertEqual(try again.open(), .unlocked)
        XCTAssertEqual(again.remembered, .used)
        XCTAssertTrue(again.hasOwnPassword)
        XCTAssertEqual(try again.decrypt(again.nodes[0].password!), "pw 1")

        try FileManager.default.removeItem(at: p.rememberedFile)
        let missing = VaultStore(paths: p)
        XCTAssertEqual(try missing.open(), .locked)
        XCTAssertEqual(missing.remembered, .missing)
        XCTAssertThrowsError(try missing.unlock(password: "wrong pass")) { XCTAssertEqual($0 as? VaultError, .wrongPassword) }
        XCTAssertFalse(exists(p.rememberedFile))
        try missing.unlock(password: "master pass 1")
        XCTAssertEqual(missing.remembered, .used)
        XCTAssertTrue(exists(p.rememberedFile))

        try writeAtomic(Data(VaultCrypto.newKey().base64EncodedString().utf8), to: p.rememberedFile)
        let other = VaultStore(paths: p)
        XCTAssertEqual(try other.open(), .locked)
        XCTAssertEqual(other.remembered, .didNotFit)
        try other.unlock(password: "master pass 1")
        XCTAssertEqual(try VaultStore(paths: p).open(), .unlocked)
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

        let again = VaultStore(paths: p)
        XCTAssertEqual(try again.open(), .locked)
        XCTAssertEqual(again.remembered, .off)
        try again.unlock(password: "master pass 1")
        XCTAssertFalse(exists(p.rememberedFile))
        // Another password while it is off: still nothing on the disk.
        try again.changeMasterPassword(current: "master pass 1", to: "new pass 2")
        XCTAssertFalse(exists(p.rememberedFile))

        let third = VaultStore(paths: p)
        XCTAssertEqual(try third.open(), .locked)
        try third.unlock(password: "new pass 2", remember: true)
        XCTAssertTrue(third.settings.rememberMaster)
        XCTAssertTrue(exists(p.rememberedFile))
        XCTAssertEqual(try VaultStore(paths: p).open(), .unlocked)
    }

    func testCheckAndBackupAfterThePasswordChanges() throws {
        let store = VaultStore(paths: paths(tempDir()))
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
        try store.disableMasterPassword(current: "master pass 1", backupKeep: 7)
        list = store.listBackups(checkAccess: true)
        XCTAssertEqual(list.map(\.access), [.key, .key, .key])
        // Without the argument no backup is made (backups are off in Settings).
        try store.enableMasterPassword("master pass 3")
        XCTAssertEqual(store.listBackups().count, 3)
    }

    /// The user's own password: the backup made before opens with it and with nothing else.
    /// Back to the default password: the backups made meanwhile open without a question.
    func testBackupsFollowThePassword() throws {
        let p = paths(tempDir())
        let store = try storeWithServer(p, password: "pw 1")
        let before = try store.backup(label: "manual").lastPathComponent
        XCTAssertEqual(access(store, before), .key)

        try store.enableMasterPassword("master pass 1")
        try store.setRemember(false)
        XCTAssertEqual(access(store, before), .key)
        // No temporary files are left in the backup folder.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: p.backupDir.path).filter { $0.hasSuffix(".tmp") }, [])
        XCTAssertEqual(try store.restoreBackup(before), .locked)
        XCTAssertEqual(access(store, before), .master)
        XCTAssertThrowsError(try store.unlock(password: "wrong pass")) { XCTAssertEqual($0 as? VaultError, .wrongPassword) }
        XCTAssertThrowsError(try store.unlock(password: VaultStore.defaultPassword)) { XCTAssertEqual($0 as? VaultError, .wrongPassword) }
        try store.unlock(password: "master pass 1")
        XCTAssertEqual(try store.decrypt(store.nodes[0].password!), "pw 1")
        XCTAssertTrue(store.settings.masterPassword)

        let during = try store.backup(label: "auto").lastPathComponent
        // Going back to the default password takes the password: a wrong one changes nothing.
        let fileBefore = try Data(contentsOf: p.vault)
        XCTAssertThrowsError(try store.disableMasterPassword(current: "wrong pass")) { XCTAssertEqual($0 as? VaultError, .wrongPassword) }
        XCTAssertThrowsError(try store.disableMasterPassword(current: "")) { XCTAssertEqual($0 as? VaultError, .wrongPassword) }
        XCTAssertEqual(try Data(contentsOf: p.vault), fileBefore)
        XCTAssertTrue(store.hasOwnPassword)
        try store.disableMasterPassword(current: "master pass 1")
        XCTAssertTrue(store.usesDefaultPassword)
        XCTAssertThrowsError(try store.disableMasterPassword(current: VaultStore.defaultPassword)) {
            XCTAssertEqual($0 as? VaultError, .masterNotOn)
        }
        for name in [before, during] { XCTAssertEqual(access(store, name), .key, name) }
        XCTAssertEqual(try store.restoreBackup(during), .unlocked)
        XCTAssertEqual(try store.decrypt(store.nodes[0].password!), "pw 1")
        XCTAssertTrue(store.hasMasterPassword)

        // A new start: the file opens without a question.
        let again = VaultStore(paths: p)
        XCTAssertEqual(try again.open(), .unlocked)
        XCTAssertEqual(try again.decrypt(again.nodes[0].password!), "pw 1")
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

        // This Mac's copy is of the new password; without it the new password is asked for.
        XCTAssertEqual(try store.restoreBackup(old), .unlocked)
        try FileManager.default.removeItem(at: p.rememberedFile)
        XCTAssertEqual(try store.restoreBackup(old), .locked)
        XCTAssertThrowsError(try store.unlock(password: "master pass 1"))
        try store.unlock(password: "new pass 2")
        XCTAssertEqual(try store.decrypt(store.nodes[0].password!), "pw 1")

        let again = VaultStore(paths: p)
        XCTAssertEqual(try again.open(), .unlocked)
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
        try store.disableMasterPassword(current: "master pass 1")
        try store.save(nodes: store.nodes)
        try store.enableMasterPassword("master pass 2")
        XCTAssertEqual(try store.nodes.map { try store.decrypt($0.password!) }, ["pw 1", "pw 2"])
    }

    /// A file spoilt that way before 0.62, and a backup made of it: the file still saves and
    /// still changes its password (the dead password stays dead, the others live), the backup
    /// is left alone and is shown as damaged.
    func testAFileWithADeadPassword() throws {
        let p = paths(tempDir())
        let store = try storeWithServer(p, password: "good")
        var f = try VaultFile.parse(Data(contentsOf: p.vault))
        var dead = Node(kind: .ssh, name: "dead", parentId: nil, order: 1)
        dead.password = try VaultCrypto.encrypt("lost", key: VaultCrypto.newKey())
        f.nodes.append(dead)
        try writeAtomic(f.serialized(), to: p.vault)
        _ = store

        let again = VaultStore(paths: p)
        XCTAssertEqual(try again.open(), .unlocked)
        let spoilt = try again.backup(label: "manual").lastPathComponent
        let spoiltData = try Data(contentsOf: p.backupDir.appendingPathComponent(spoilt))
        XCTAssertEqual(access(again, spoilt), .damaged)
        try again.save(nodes: again.nodes)
        try again.enableMasterPassword("master pass 1")
        XCTAssertEqual(try again.decrypt(again.nodes[0].password!), "good")
        XCTAssertThrowsError(try again.decrypt(again.nodes[1].password!))
        XCTAssertEqual(try Data(contentsOf: p.backupDir.appendingPathComponent(spoilt)), spoiltData)
        try again.disableMasterPassword(current: "master pass 1")
        XCTAssertEqual(try again.decrypt(again.nodes[0].password!), "good")
    }

    /// Another Mac's file or backup with the default password opens here without a question.
    func testAnotherMacsDefaultPassword() throws {
        let p = paths(tempDir())
        let store = try storeWithServer(p, password: "mine")
        let foreignStore = try storeWithServer(paths(tempDir()), password: "foreign")
        let foreign = p.backupDir.appendingPathComponent("Connections-2026-02-02T00-00-00-000Z-manual.orkestro")
        try FileManager.default.createDirectory(at: p.backupDir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: try foreignStore.backup(label: "manual"), to: foreign)
        XCTAssertEqual(access(store, foreign.lastPathComponent), .key)
        XCTAssertEqual(try store.restoreBackup(foreign.lastPathComponent), .unlocked)
        XCTAssertEqual(try store.decrypt(store.nodes[0].password!), "foreign")
        // The copy of the key is this file's now.
        let again = VaultStore(paths: p)
        XCTAssertEqual(try again.open(), .unlocked)
        XCTAssertEqual(again.remembered, .used)
    }

    /// The connections file is deleted to look at a fresh start: the backup made before restores.
    func testDeletedConnectionsFile() throws {
        let p = paths(tempDir())
        let store = try storeWithServer(p, password: "pw 1")
        let backup = try store.backup(label: "manual").lastPathComponent
        try FileManager.default.removeItem(at: p.vault)
        let fresh = VaultStore(paths: p)
        try fresh.open()
        XCTAssertTrue(fresh.nodes.isEmpty)
        XCTAssertEqual(access(fresh, backup), .key)
        _ = try fresh.restoreBackup(backup)
        XCTAssertEqual(try fresh.decrypt(fresh.nodes[0].password!), "pw 1")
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

/// Settings → Security → Backups → Folder.
final class BackupFolderTests: XCTestCase {
    func paths(_ dir: URL) -> VaultPaths {
        VaultPaths(documents: dir.appendingPathComponent("d"), support: dir.appendingPathComponent("s"))
    }

    func names(_ dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    }

    func storeWithServer(_ p: VaultPaths) throws -> VaultStore {
        let store = VaultStore(paths: p)
        try store.open()
        var n = Node(kind: .ssh, name: "server", parentId: nil, order: 0)
        n.password = try store.encrypt("pw 1")
        try store.save(nodes: [n])
        return store
    }

    /// Choosing a folder moves the backups into it; new ones go there; other files in either
    /// folder are left alone, also when old backups are thrown away.
    func testChosenFolder() throws {
        let dir = tempDir()
        let p = paths(dir)
        let store = try storeWithServer(p)
        let first = try store.backup(label: "manual").lastPathComponent
        XCTAssertNil(store.chosenBackupDir)
        XCTAssertEqual(store.backupDir.path, p.backupDir.path)
        try Data("mine".utf8).write(to: p.backupDir.appendingPathComponent("notes.txt"))

        let chosen = dir.appendingPathComponent("archive")
        // A folder that is not there cannot be chosen.
        XCTAssertThrowsError(try store.setBackupFolder(chosen))
        XCTAssertNil(store.chosenBackupDir)
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        try Data("other".utf8).write(to: chosen.appendingPathComponent("contract.pdf"))
        try store.setBackupFolder(chosen)
        XCTAssertEqual(store.chosenBackupDir?.path, chosen.path)
        XCTAssertFalse(store.chosenBackupDirMissing)
        XCTAssertEqual(names(p.backupDir), ["notes.txt"])
        XCTAssertEqual(names(chosen), [first, "contract.pdf"].sorted())
        XCTAssertEqual(store.listBackups().map(\.name), [first])

        // New backups go there; keeping one of them leaves the other files alone.
        let second = try store.backup(label: "auto", keep: 1).lastPathComponent
        XCTAssertEqual(names(chosen), [second, "contract.pdf"].sorted())
        XCTAssertEqual(names(p.backupDir), ["notes.txt"])

        // A new start reads the folder from the file, also before the file is opened.
        let again = VaultStore(paths: p)
        XCTAssertNil(try again.backupIfNewVersion("0.1"))
        let third = try XCTUnwrap(try again.backupIfNewVersion("0.2")).lastPathComponent
        XCTAssertTrue(names(chosen).contains(third))
        XCTAssertEqual(names(p.backupDir), ["notes.txt"])
        try again.open()
        XCTAssertEqual(again.listBackups().count, 2)

        // Back to the standard folder: the backups come back.
        try again.setBackupFolder(p.backupDir)
        XCTAssertNil(again.chosenBackupDir)
        XCTAssertEqual(names(chosen), ["contract.pdf"])
        XCTAssertEqual(again.listBackups().count, 2)
    }

    /// The chosen folder is not there (a disk that is not plugged in): backups go to the
    /// standard folder, and move into the chosen one when it is back.
    func testChosenFolderGoneAndBack() throws {
        let dir = tempDir()
        let p = paths(dir)
        let store = try storeWithServer(p)
        let chosen = dir.appendingPathComponent("disk")
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        try store.setBackupFolder(chosen)
        let first = try store.backup(label: "manual").lastPathComponent

        let away = dir.appendingPathComponent("unplugged")
        try FileManager.default.moveItem(at: chosen, to: away)
        XCTAssertTrue(store.chosenBackupDirMissing)
        XCTAssertEqual(store.backupDir.path, p.backupDir.path)
        let second = try store.backup(label: "auto").lastPathComponent
        XCTAssertEqual(names(p.backupDir), [second])
        XCTAssertEqual(store.listBackups().map(\.name), [second])
        // The password changes meanwhile: the backup that is here follows it.
        try store.enableMasterPassword("master pass 1")
        XCTAssertEqual(store.listBackups(checkAccess: true).map(\.access), [.key])

        try FileManager.default.moveItem(at: away, to: chosen)
        XCTAssertFalse(store.chosenBackupDirMissing)
        XCTAssertEqual(store.gatherBackups(), 1)
        XCTAssertEqual(names(p.backupDir), [])
        XCTAssertEqual(names(chosen), [first, second].sorted())
        // The one that was away still has the password of its time (the default one here).
        XCTAssertEqual(store.listBackups(checkAccess: true).first { $0.name == first }?.access, .key)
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
        try FileManager.default.removeItem(at: p.rememberedFile)
        XCTAssertEqual(try store.restoreBackup(early), .locked)
        XCTAssertThrowsError(try store.unlock(password: VaultStore.defaultPassword))
        try store.unlock(password: "master pass 1")
        XCTAssertEqual(try store.decrypt(store.nodes[0].password!), "pw 1")
        XCTAssertEqual(store.chosenBackupDir?.path, chosen.path)
        XCTAssertEqual(try VaultFile.parse(Data(contentsOf: p.vault)).settings.string("backupFolder"), chosen.path)
        XCTAssertEqual(names(p.backupDir), [])
    }
}

/// A file of before 0.61 has no password: its key is in the key file. Opening it gives it the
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

    func testOldFileGetsTheDefaultPassword() throws {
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

        let store = VaultStore(paths: p)
        XCTAssertEqual(try store.open(), .unlocked)
        XCTAssertNil(store.passwordError)
        XCTAssertTrue(store.hasMasterPassword)
        XCTAssertTrue(store.usesDefaultPassword)
        XCTAssertTrue(store.settings.masterPassword)
        XCTAssertEqual(try store.decrypt(store.nodes[0].password!), "pw now")
        XCTAssertEqual(keyFiles(p), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: p.rememberedFile.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: p.backupDir.path).filter { $0.hasSuffix(".tmp") }, [])

        func access(_ name: String) -> BackupInfo.Access? { store.listBackups(checkAccess: true).first { $0.name == name }?.access }
        XCTAssertEqual(access(b1), .key)
        XCTAssertEqual(access(b2), .key)
        XCTAssertEqual(access(b3), .otherKey)
        XCTAssertEqual(try Data(contentsOf: p.backupDir.appendingPathComponent(b3)), foreignData)
        XCTAssertEqual(access(b4), .damaged)

        // A new start, also without this Mac's copy of the key; the backups restore.
        try FileManager.default.removeItem(at: p.rememberedFile)
        let again = VaultStore(paths: p)
        XCTAssertEqual(try again.open(), .unlocked)
        XCTAssertEqual(try again.decrypt(again.nodes[0].password!), "pw now")
        XCTAssertEqual(try again.restoreBackup(b2), .unlocked)
        XCTAssertEqual(try again.decrypt(again.nodes[0].password!), "pw earlier")
        XCTAssertEqual(try again.restoreBackup(b1), .unlocked)
        XCTAssertEqual(try again.decrypt(again.nodes[0].password!), "pw backup")
    }

    /// The key file holds another key, the file's own key is kept beside it (the connections
    /// file was put back by hand): it is found, and the file gets its password.
    func testOpenFindsAKeptKey() throws {
        let p = paths(tempDir())
        let key = VaultCrypto.newKey()
        try writeAtomic(try oldFile(password: "pw 1", key: key), to: p.vault)
        try writeAtomic(keyText(VaultCrypto.newKey()), to: p.keyFile)
        try writeAtomic(keyText(key), to: URL(fileURLWithPath: p.keyFile.path + ".20260101-000000"))
        let store = VaultStore(paths: p)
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
        XCTAssertThrowsError(try VaultStore(paths: p).open()) { XCTAssertEqual($0 as? VaultError, .noKey) }
        XCTAssertEqual(try Data(contentsOf: p.vault), data)
    }

    /// An old backup whose key is still here restores into a file with a password.
    func testOldBackupRestores() throws {
        let p = paths(tempDir())
        let store = VaultStore(paths: p)
        try store.open()
        let key = VaultCrypto.newKey()
        try writeAtomic(keyText(key), to: p.keyFile)
        let name = "Connections-2026-02-01T00-00-00-000Z-manual.orkestro"
        try writeAtomic(try oldFile(password: "old pw", key: key), to: p.backupDir.appendingPathComponent(name))
        XCTAssertEqual(store.listBackups(checkAccess: true).first { $0.name == name }?.access, .key)
        XCTAssertEqual(try store.restoreBackup(name), .unlocked)
        XCTAssertEqual(try store.decrypt(store.nodes[0].password!), "old pw")
        XCTAssertTrue(store.usesDefaultPassword)
        XCTAssertEqual(keyFiles(p), [])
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
}

final class HelperSandboxTests: XCTestCase {
    func testFoldersHiddenFromTheRdpHelper() {
        let home = URL(fileURLWithPath: "/Users/testuser")
        XCTAssertEqual(VaultPaths.privateFolders(home: home), [
            "/Users/testuser/Documents/Orkestro X",
            "/Users/testuser/Library/Application Support/Orkestro X",
            "/Users/testuser/Documents/Orkestro",
            "/Users/testuser/Library/Application Support/Orkestro",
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
