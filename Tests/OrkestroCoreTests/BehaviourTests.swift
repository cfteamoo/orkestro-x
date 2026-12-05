import Foundation
import XCTest

@testable import OrkestroCore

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

final class MasterPasswordTests: XCTestCase {
    func testCheckAndBackupAfterTheKeyChanges() throws {
        let dir = tempDir()
        let store = VaultStore(paths: VaultPaths(documents: dir.appendingPathComponent("d"), support: dir.appendingPathComponent("s")))
        try store.open()
        XCTAssertFalse(store.isMasterPassword("anything"))
        try store.backup(label: "manual")
        try store.enableMasterPassword("master pass 1", backupKeep: 7)
        XCTAssertTrue(store.isMasterPassword("master pass 1"))
        XCTAssertFalse(store.isMasterPassword("master pass 2"))
        XCTAssertFalse(store.isMasterPassword(""))
        // The newest backup was made with the new key: there is one to go back to.
        var list = store.listBackups(checkAccess: true)
        XCTAssertEqual(list.map(\.access), [.master, .otherKey])
        XCTAssertEqual(list.first?.kind, .auto)
        try store.disableMasterPassword(backupKeep: 7)
        list = store.listBackups(checkAccess: true)
        XCTAssertEqual(list.first?.access, .key)
        XCTAssertEqual(list.count, 3)
        // Without the argument no backup is made (backups are off in Settings).
        try store.enableMasterPassword("master pass 3")
        XCTAssertEqual(store.listBackups().count, 3)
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
