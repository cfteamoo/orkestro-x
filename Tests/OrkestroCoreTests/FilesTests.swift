import Foundation
import XCTest

@testable import OrkestroCore
@testable import OrkestroNet

final class RemoteFilesTests: XCTestCase {
    func testPaths() {
        XCTAssertEqual(RemotePath.join("/", "etc"), "/etc")
        XCTAssertEqual(RemotePath.join("/var/", "log"), "/var/log")
        XCTAssertEqual(RemotePath.join("", "x"), "/x")
        XCTAssertEqual(RemotePath.parent("/var/log"), "/var")
        XCTAssertEqual(RemotePath.parent("/var"), "/")
        XCTAssertEqual(RemotePath.parent("/"), "/")
        XCTAssertEqual(RemotePath.base("/var/log/"), "log")
        XCTAssertEqual(RemotePath.base("/"), "/")
        XCTAssertEqual(RemotePath.crumbs("/var/log").map(\.path), ["/", "/var", "/var/log"])
    }

    func testModesAndNames() {
        XCTAssertEqual(RemoteFiles.modeString(0o040755), "drwxr-xr-x")
        XCTAssertEqual(RemoteFiles.modeString(0o100644), "-rw-r--r--")
        XCTAssertEqual(RemoteFiles.modeString(0o104755), "-rwsr-xr-x")
        XCTAssertEqual(RemoteFiles.modeString(0o041777), "drwxrwxrwt")
        XCTAssertEqual(RemoteFiles.modeString(0o101644), "-rw-r--r-T")
        XCTAssertEqual(RemoteFiles.permsToOctal("drwxr-xr-x"), "755")
        XCTAssertEqual(RemoteFiles.permsToOctal("rw-r-----"), "640")
        XCTAssertEqual(RemoteFiles.parseOctal("0755"), 0o755)
        XCTAssertNil(RemoteFiles.parseOctal("789"))
        XCTAssertNil(RemoteFiles.parseOctal("12"))
        XCTAssertTrue(RemoteFiles.validName("a b.txt"))
        XCTAssertFalse(RemoteFiles.validName(".."))
        XCTAssertFalse(RemoteFiles.validName("a/b"))
        XCTAssertFalse(RemoteFiles.validName("  "))
        XCTAssertEqual(RemoteFiles.owner(fromLongname: "-rw-r--r--  1 root  wheel  4100 Nov  3 08:55 nginx.conf"), "root")
        let taken: Set<String> = ["file.txt", "file (2).txt", "dir"]
        XCTAssertEqual(RemoteFiles.freeName("file.txt") { taken.contains($0) }, "file (3).txt")
        XCTAssertEqual(RemoteFiles.freeName("dir") { taken.contains($0) }, "dir (2)")
        XCTAssertEqual(RemoteFiles.freeName("new") { taken.contains($0) }, "new")
        XCTAssertEqual(RemoteFiles.safeLocalName("a:b"), "a_b")
        XCTAssertTrue(RemoteFiles.isBinary("photo.JPG"))
        XCTAssertTrue(RemoteFiles.isBinary("backup.tar.gz"))
        XCTAssertFalse(RemoteFiles.isBinary("nginx.conf"))
        XCTAssertFalse(RemoteFiles.isBinary(".bashrc"))
    }

    func testSorting() {
        let list = [
            RemoteEntry(name: "file10", kind: .file, size: 5),
            RemoteEntry(name: "File2", kind: .file, size: 50),
            RemoteEntry(name: "zdir", kind: .dir),
            RemoteEntry(name: "alink", kind: .link, linkTo: .dir),
            RemoteEntry(name: ".hidden", kind: .file, size: 1)
        ]
        XCTAssertEqual(RemoteFiles.sorted(list, by: .name, descending: false).map(\.name), ["alink", "zdir", ".hidden", "File2", "file10"])
        XCTAssertEqual(RemoteFiles.sorted(list, by: .size, descending: true).map(\.name), ["zdir", "alink", "File2", "file10", ".hidden"])
        XCTAssertEqual(RemoteFiles.visible(list, showHidden: false).count, 4)
    }
}

final class FtpListingTests: XCTestCase {
    let now = ISO8601DateFormatter().date(from: "2026-03-10T12:00:00Z")!

    func testMlsd() {
        let e = FtpListing.parseMlsd("type=file;size=1234;modify=20240115103000;UNIX.mode=0644;UNIX.owner=web; index.html")
        XCTAssertEqual(e?.name, "index.html")
        XCTAssertEqual(e?.kind, .file)
        XCTAssertEqual(e?.size, 1234)
        XCTAssertEqual(e?.perms, "-rw-r--r--")
        XCTAssertEqual(e?.owner, "web")
        XCTAssertEqual(e?.mtime, ISO8601DateFormatter().date(from: "2024-01-15T10:30:00Z"))
        XCTAssertEqual(FtpListing.parseMlsd("UNIX.mode=0755;type=dir; my folder")?.perms, "drwxr-xr-x")
        XCTAssertEqual(FtpListing.parseMlsd("type=dir; my folder")?.name, "my folder")
        XCTAssertNil(FtpListing.parseMlsd("type=cdir; ."))
        XCTAssertEqual(FtpListing.parseMlsd("type=OS.unix=symlink;size=4; ln")?.kind, .link)
    }

    func testUnix() {
        let a = FtpListing.parseList("drwxr-xr-x    2 1000     1000         4096 Jan 15 10:30 some dir", now: now)
        XCTAssertEqual(a?.name, "some dir")
        XCTAssertEqual(a?.kind, .dir)
        XCTAssertEqual(a?.perms, "drwxr-xr-x")
        XCTAssertEqual(a?.owner, "1000")
        XCTAssertEqual(a?.mtime, ISO8601DateFormatter().date(from: "2026-01-15T10:30:00Z"))
        // A date "in the future" without a year is last year's.
        let b = FtpListing.parseList("-rw-r--r--   1 ftp ftp  77 Dec 24 08:00 notes.txt", now: now)
        XCTAssertEqual(b?.mtime, ISO8601DateFormatter().date(from: "2025-12-24T08:00:00Z"))
        XCTAssertEqual(b?.size, 77)
        let c = FtpListing.parseList("-rw-r--r--   1 owner group 1048576 Mar  3  2019 old.tar.gz", now: now)
        XCTAssertEqual(c?.size, 1_048_576)
        XCTAssertEqual(c?.mtime, ISO8601DateFormatter().date(from: "2019-03-03T00:00:00Z"))
        let d = FtpListing.parseList("lrwxrwxrwx   1 root root 11 Feb  1 09:00 latest -> release-2.0", now: now)
        XCTAssertEqual(d?.name, "latest")
        XCTAssertEqual(d?.kind, .link)
        let e = FtpListing.parseList("-rw-r--r--   1 owner   512 Feb  1 09:00 nogroup.txt", now: now)
        XCTAssertEqual(e?.name, "nogroup.txt")
        XCTAssertEqual(e?.size, 512)
        XCTAssertNil(FtpListing.parseList("total 24", now: now))
        XCTAssertNil(FtpListing.parseList("drwxr-xr-x 2 u g 4096 Jan 15 10:30 .", now: now))
    }

    func testDos() {
        let a = FtpListing.parseList("01-15-24  10:30PM       <DIR>          Shared Docs")
        XCTAssertEqual(a?.name, "Shared Docs")
        XCTAssertEqual(a?.kind, .dir)
        XCTAssertEqual(a?.mtime, ISO8601DateFormatter().date(from: "2024-01-15T22:30:00Z"))
        let b = FtpListing.parseList("12-01-2023  09:05AM             1,234 report.pdf")
        XCTAssertEqual(b?.size, 1234)
        XCTAssertEqual(b?.kind, .file)
    }

    func testFtpUrls() {
        let o = FtpBackend.Options(host: "ftp.example.com", port: 21, user: "u", password: "p", encryption: .explicit)
        XCTAssertEqual(FtpBackend.url(o, "/var/www/a b.txt", dir: false), "ftp://ftp.example.com:21/%2Fvar/www/a%20b.txt")
        XCTAssertEqual(FtpBackend.url(o, "/", dir: true), "ftp://ftp.example.com:21/%2F")
        XCTAssertEqual(FtpBackend.url(o, "/home/u", dir: true), "ftp://ftp.example.com:21/%2Fhome/u/")
        var i = o
        i.encryption = .implicit
        i.host = "::1"
        XCTAssertEqual(FtpBackend.rootURL(i), "ftps://[::1]:21/")
        XCTAssertEqual(CurlConn.commonName("C = US, O = Example, CN = ftp.example.com"), "ftp.example.com")
        XCTAssertEqual(CurlConn.commonName("/C=US/CN=localhost"), "localhost")
    }
}

/// A server in memory, for the transfer queue.
final class MemoryBackend: FileBackend, @unchecked Sendable {
    var files: [String: Data] = [:]
    var dirs: Set<String> = ["/"]
    var onLost: (@Sendable (String?) -> Void)?
    let lock = NSLock()
    /// Slow transfers (seconds per file) to test cancel and parallel limits.
    var delay: TimeInterval = 0
    var running = 0
    var maxRunning = 0
    /// Paths written, as they came (a dictionary takes both ways of writing "й" for one key).
    var uploaded: [String] = []
    /// Every upload fails with it.
    var uploadError: FilesError?

    func home() throws -> String { "/" }

    func list(_ path: String) throws -> [RemoteEntry] {
        lock.lock()
        defer { lock.unlock() }
        guard dirs.contains(path) else { throw FilesError.notFound(path) }
        let prefix = path == "/" ? "/" : path + "/"
        var out: [RemoteEntry] = []
        for d in dirs where d != path && d.hasPrefix(prefix) && !d.dropFirst(prefix.count).contains("/") {
            out.append(RemoteEntry(name: String(d.dropFirst(prefix.count)), kind: .dir))
        }
        for (f, data) in files where f.hasPrefix(prefix) && !f.dropFirst(prefix.count).contains("/") {
            out.append(RemoteEntry(name: String(f.dropFirst(prefix.count)), kind: .file, size: Int64(data.count)))
        }
        return out
    }

    func stat(_ path: String) throws -> RemoteKind? {
        lock.lock()
        defer { lock.unlock() }
        return dirs.contains(path) ? .dir : files[path] != nil ? .file : nil
    }

    func mkdir(_ path: String) throws {
        lock.lock()
        defer { lock.unlock() }
        if dirs.contains(path) || files[path] != nil { throw FilesError.exists(path) }
        dirs.insert(path)
    }

    func rename(_ from: String, to: String) throws {
        lock.lock()
        defer { lock.unlock() }
        if let d = files.removeValue(forKey: from) { files[to] = d } else { throw FilesError.notFound(from) }
    }

    func remove(_ path: String, isDir: Bool) throws {
        lock.lock()
        defer { lock.unlock() }
        if isDir {
            let prefix = path + "/"
            if files.keys.contains(where: { $0.hasPrefix(prefix) }) || dirs.contains(where: { $0.hasPrefix(prefix) }) {
                throw FilesError.notEmpty(path)
            }
            dirs.remove(path)
        } else {
            files[path] = nil
        }
    }

    func chmod(_ path: String, mode: UInt) throws {}

    private func slow(_ cancel: CancelFlag) throws {
        lock.lock()
        running += 1
        maxRunning = max(maxRunning, running)
        lock.unlock()
        defer {
            lock.lock()
            running -= 1
            lock.unlock()
        }
        let end = Date().addingTimeInterval(delay)
        while Date() < end {
            if cancel.isCancelled { throw FilesError.canceled }
            usleep(5000)
        }
    }

    func download(_ remote: String, to local: URL, cancel: CancelFlag, onBytes: @escaping @Sendable (Int64) -> Void) throws {
        try slow(cancel)
        lock.lock()
        let d = files[remote]
        lock.unlock()
        guard let d else { throw FilesError.notFound(remote) }
        try d.write(to: local)
        onBytes(Int64(d.count))
    }

    func upload(_ local: URL, to remote: String, cancel: CancelFlag, onBytes: @escaping @Sendable (Int64) -> Void) throws {
        try slow(cancel)
        if let e = uploadError { throw e }
        let d = try Data(contentsOf: local)
        lock.lock()
        files[remote] = d
        uploaded.append(remote)
        lock.unlock()
        onBytes(Int64(d.count))
    }

    func close() {}
}

final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [TransferInfo] = []
    func add(_ e: TransferInfo) { lock.lock(); all.append(e); lock.unlock() }
    var list: [TransferInfo] { lock.lock(); defer { lock.unlock() }; return all }
    func last(_ id: UUID) -> TransferInfo? { list.last { $0.id == id } }
    func wait(_ ids: [UUID], timeout: TimeInterval = 10) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if ids.allSatisfy({ last($0)?.finished == true }) { return }
            usleep(10000)
        }
    }
}

func tempDir(_ name: String) -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("orkx-\(name)-\(UUID().uuidString.prefix(8))")
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

final class FilesEngineTests: XCTestCase {
    func testDownloadFolderAndFreeNames() throws {
        let b = MemoryBackend()
        b.dirs = ["/", "/site", "/site/css"]
        b.files = ["/site/index.html": Data("hello".utf8), "/site/css/a.css": Data("body{}".utf8)]
        let events = Events()
        let engine = FilesEngine(backend: b, tmpRoot: tempDir("tmp"), parallel: { 2 }, onEvent: events.add)
        let dest = tempDir("dest")
        try Data().write(to: dest.appendingPathComponent("site"))
        let ids = engine.download([("/site", RemoteEntry(name: "site", kind: .dir))], to: dest)
        events.wait(ids)
        let e = try XCTUnwrap(events.last(ids[0]))
        XCTAssertEqual(e.state, .done)
        XCTAssertEqual(e.total, 11)
        XCTAssertEqual(e.done, 11)
        XCTAssertEqual(e.local?.lastPathComponent, "site (2)")
        XCTAssertEqual(try String(contentsOf: dest.appendingPathComponent("site (2)/css/a.css"), encoding: .utf8), "body{}")
        XCTAssertEqual(events.list.first?.state, .queued)
        engine.close()
    }

    /// Every progress event during a transfer says "running" with the full size (they said
    /// "queued" with no size, and the window's bar gave way to "queued" until the transfer ended).
    func testProgressEventsAreRunning() throws {
        let b = MemoryBackend()
        b.dirs = ["/", "/site"]
        b.files = ["/site/a.txt": Data("hello".utf8), "/site/b.txt": Data("world!".utf8)]
        b.delay = 0.05
        let events = Events()
        let engine = FilesEngine(backend: b, tmpRoot: tempDir("tmp"), parallel: { 1 }, onEvent: events.add)
        let ids = engine.download([("/site", RemoteEntry(name: "site", kind: .dir))], to: tempDir("dest"))
        events.wait(ids)
        let mine = events.list.filter { $0.id == ids[0] }
        XCTAssertEqual(mine.first?.state, .queued)
        XCTAssertEqual(mine.last?.state, .done)
        let middle = mine.dropFirst().dropLast()
        XCTAssertFalse(middle.isEmpty)
        for e in middle {
            XCTAssertEqual(e.state, .running)
            XCTAssertEqual(e.total, 11)
        }
        XCTAssertTrue(middle.contains { $0.done > 0 }, "a progress event with bytes done")
        engine.close()
    }

    func testUploadFolderReplacesAndRemoves() async throws {
        let b = MemoryBackend()
        b.dirs = ["/", "/up"]
        b.files = ["/up/proj/readme.md": Data("old".utf8)]
        b.dirs.insert("/up/proj")
        let src = tempDir("src").appendingPathComponent("proj")
        try FileManager.default.createDirectory(at: src.appendingPathComponent("lib"), withIntermediateDirectories: true)
        try Data("new".utf8).write(to: src.appendingPathComponent("readme.md"))
        try Data("x".utf8).write(to: src.appendingPathComponent("lib/a.c"))
        let events = Events()
        let engine = FilesEngine(backend: b, tmpRoot: tempDir("tmp"), parallel: { 1 }, onEvent: events.add)
        let ids = engine.upload([src], to: "/up")
        events.wait(ids)
        XCTAssertEqual(events.last(ids[0])?.state, .done)
        XCTAssertEqual(b.files["/up/proj/readme.md"], Data("new".utf8))
        XCTAssertEqual(b.files["/up/proj/lib/a.c"], Data("x".utf8))
        let names = try await engine.existing(["proj", "other"], in: "/up")
        XCTAssertEqual(names, ["proj"])
        try await engine.remove([(path: "/up/proj", isDir: true)])
        XCTAssertNil(try b.stat("/up/proj"))
        XCTAssertTrue(b.files.isEmpty)
        engine.close()
    }

    func testParallelLimitAndCancel() throws {
        let b = MemoryBackend()
        b.delay = 0.3
        for i in 0..<5 { b.files["/f\(i)"] = Data(repeating: 1, count: 10) }
        let events = Events()
        let engine = FilesEngine(backend: b, tmpRoot: tempDir("tmp"), parallel: { 2 }, onEvent: events.add)
        let dest = tempDir("dest")
        let ids = engine.download((0..<5).map { ("/f\($0)", RemoteEntry(name: "f\($0)", kind: .file, size: 10)) }, to: dest)
        usleep(50000)
        engine.cancel(ids[0]) // running
        engine.cancel(ids[4]) // waiting
        events.wait(ids)
        XCTAssertEqual(events.last(ids[0])?.state, .canceled)
        XCTAssertEqual(events.last(ids[4])?.state, .canceled)
        XCTAssertEqual(events.last(ids[1])?.state, .done)
        XCTAssertLessThanOrEqual(b.maxRunning, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.appendingPathComponent("f4").path))
        engine.close()
    }

    /// A name with "й" and "ё" in two parts (macOS) goes to the server with whole characters —
    /// or as the server already has it.
    func testNamesGoWithWholeCharacters() throws {
        let parts = "Счёт Йод.txt", whole = "Счёт Йод.txt"
        func bytes(_ s: String?) -> [UInt8] { Array((s ?? "").utf8) }
        XCTAssertNotEqual(bytes(parts), bytes(whole))
        XCTAssertEqual(bytes(RemoteFiles.nameOnServer(parts) { [] }), bytes(whole))
        XCTAssertEqual(bytes(RemoteFiles.nameOnServer(whole) { [] }), bytes(whole))
        // The server has the file under the name in parts (an older Orkestro sent it): that one.
        XCTAssertEqual(bytes(RemoteFiles.nameOnServer(parts) { ["a.txt", parts] }), bytes(parts))
        XCTAssertEqual(bytes(RemoteFiles.nameOnServer(whole) { ["a.txt", parts] }), bytes(parts))
        // Both are there: the one with whole characters.
        XCTAssertEqual(bytes(RemoteFiles.nameOnServer(parts) { [parts, whole] }), bytes(whole))
        // A name with one way of writing: the folder is not read.
        XCTAssertEqual(RemoteFiles.nameOnServer("notes.txt") { XCTFail("read the folder"); return [] }, "notes.txt")
        XCTAssertEqual(RemoteFiles.nameOnServer("Привет.txt") { XCTFail("read the folder"); return [] }, "Привет.txt")

        let b = MemoryBackend()
        b.dirs = ["/", "/up"]
        let dirParts = "Отчёты", dirWhole = "Отчёты"
        let src = tempDir("src").appendingPathComponent(dirParts)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: src.appendingPathComponent(parts))
        let events = Events()
        let engine = FilesEngine(backend: b, tmpRoot: tempDir("tmp"), parallel: { 1 }, onEvent: events.add)
        let ids = engine.upload([src], to: "/up")
        events.wait(ids)
        XCTAssertEqual(events.last(ids[0])?.state, .done, events.last(ids[0])?.error ?? "")
        XCTAssertEqual(b.uploaded.map(bytes), [bytes("/up/" + dirWhole + "/" + whole)])
        engine.close()
    }
}

/// Files opened for editing: every save reaches the server, or the user is told.
final class EditedFilesTests: XCTestCase {
    private final class Notices: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [EditedFiles.Notice.Kind] = []
        func add(_ n: EditedFiles.Notice) { lock.lock(); all.append(n.kind); lock.unlock() }
        var list: [EditedFiles.Notice.Kind] { lock.lock(); defer { lock.unlock() }; return all }
    }

    private func until(_ timeout: TimeInterval = 8, _ done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end, !done() { try await Task.sleep(nanoseconds: 20_000_000) }
    }

    private var clock = Date()
    /// A save in the editor: a new content and a newer time, in one step (as editors do it: a
    /// new file takes the old one's place). In two steps it could be seen as two saves.
    private func save(_ text: String, _ url: URL) throws {
        let new = url.deletingLastPathComponent().appendingPathComponent("saving-\(UUID().uuidString)")
        try Data(text.utf8).write(to: new)
        clock = clock.addingTimeInterval(5)
        try FileManager.default.setAttributes([.modificationDate: clock], ofItemAtPath: new.path)
        XCTAssertEqual(rename(new.path, url.path), 0)
    }

    private struct Tab {
        let backend: MemoryBackend
        let notices: Notices
        let events: Events
        let edited: EditedFiles
        let engine: FilesEngine
        let local: URL
        var onServer: String { backend.files["/etc/app.conf"].map { String(decoding: $0, as: UTF8.self) } ?? "" }
        func connect() -> FilesEngine {
            let e = FilesEngine(backend: backend, tmpRoot: tempDir("tmp"), parallel: { 1 }, onEvent: events.add)
            edited.attach(e)
            return e
        }
    }

    private func open() async throws -> Tab {
        let told = Notices()
        let backend = MemoryBackend()
        backend.files["/etc/app.conf"] = Data("a=1".utf8)
        backend.dirs.insert("/etc")
        let events = Events()
        let engine = FilesEngine(backend: backend, tmpRoot: tempDir("tmp"), parallel: { 1 }, onEvent: events.add)
        let edited = EditedFiles(tmpRoot: tempDir("edited"), interval: 0.05, retryAfter: 0.4, onNotice: told.add)
        edited.attach(engine)
        let local = try await engine.fetchForOpening(
            "/etc/app.conf", entry: RemoteEntry(name: "app.conf", kind: .file, size: 3), edit: true, into: edited.folder)
        XCTAssertEqual(try String(contentsOf: local, encoding: .utf8), "a=1")
        edited.watch(local: local, remote: "/etc/app.conf", name: "app.conf")
        return Tab(backend: backend, notices: told, events: events, edited: edited, engine: engine, local: local)
    }

    func testSavesGoToTheServer() async throws {
        let t = try await open()
        for text in ["a=2", "a=3"] {
            try save(text, t.local)
            XCTAssertEqual(t.edited.unsent, ["app.conf"])
            try await until { t.onServer == text && t.edited.unsent.isEmpty }
            XCTAssertEqual(t.onServer, text)
            XCTAssertEqual(t.edited.unsent, [])
        }
        XCTAssertTrue(t.events.list.contains { $0.direction == .up && $0.purpose == .edit && $0.state == .done })
        XCTAssertEqual(t.notices.list, [])
        t.edited.close()
        t.engine.close()
    }

    /// The connection drops, the user goes on editing, then presses Reconnect.
    func testSavesWithoutAConnectionGoAfterReconnect() async throws {
        let t = try await open()
        t.edited.attach(nil)
        t.engine.close()
        try save("a=2", t.local)
        try await until { !t.notices.list.isEmpty }
        try save("a=3", t.local)
        // Longer than a closed connection keeps its own temporary folder (2 s).
        try await Task.sleep(nanoseconds: 2_500_000_000)
        XCTAssertEqual(t.notices.list, [.waiting])
        XCTAssertEqual(t.edited.unsent, ["app.conf"])
        XCTAssertEqual(t.onServer, "a=1")
        let again = t.connect()
        try await until { t.notices.list.count == 2 }
        XCTAssertEqual(t.notices.list, [.waiting, .sent])
        XCTAssertEqual(t.onServer, "a=3")
        XCTAssertEqual(t.edited.unsent, [])
        // And the next save goes as ever.
        try save("a=4", t.local)
        try await until { t.onServer == "a=4" }
        XCTAssertEqual(t.onServer, "a=4")
        t.edited.close()
        again.close()
    }

    /// The connection drops while a save is on its way.
    func testAnUploadCutOffGoesAgain() async throws {
        let t = try await open()
        t.backend.delay = 5 // cut off long before
        try save("a=2", t.local)
        try await until { t.events.list.contains { $0.direction == .up && $0.state == .running } }
        t.edited.attach(nil)
        t.engine.close()
        try await until { !t.notices.list.isEmpty }
        XCTAssertEqual(t.notices.list, [.waiting])
        t.backend.delay = 0
        let again = t.connect()
        try await until { t.onServer == "a=2" && t.edited.unsent.isEmpty }
        XCTAssertEqual(t.onServer, "a=2")
        XCTAssertEqual(t.edited.unsent, [])
        t.edited.close()
        again.close()
    }

    /// The server refuses a save: said each time, not tried again by itself; the next save goes.
    func testARefusedSaveIsTold() async throws {
        let t = try await open()
        t.backend.uploadError = .denied("/etc/app.conf")
        try save("a=2", t.local)
        try await until { !t.notices.list.isEmpty }
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(t.notices.list, [.failed(FilesError.denied("/etc/app.conf").message)])
        XCTAssertEqual(t.edited.unsent, ["app.conf"])
        t.backend.uploadError = nil
        try save("a=3", t.local)
        try await until { t.notices.list.count == 2 }
        XCTAssertEqual(t.notices.list.last, .sent)
        XCTAssertEqual(t.onServer, "a=3")
        t.edited.close()
        t.engine.close()
    }

    /// No answer, and the tab still counts as connected (FTP): tried again by itself.
    func testNoAnswerIsTriedAgain() async throws {
        let t = try await open()
        t.backend.uploadError = .lost
        try save("a=2", t.local)
        try await until { !t.notices.list.isEmpty }
        t.backend.uploadError = nil
        try await until { t.notices.list.count == 2 }
        XCTAssertEqual(t.notices.list, [.waiting, .sent])
        XCTAssertEqual(t.onServer, "a=2")
        t.edited.close()
        t.engine.close()
    }

    /// The cross in the transfer list: that save is let go without a word.
    func testACancelledSaveIsLetGo() async throws {
        let t = try await open()
        t.backend.delay = 5 // cut off long before
        try save("a=2", t.local)
        try await until { t.events.list.contains { $0.direction == .up && $0.state == .running } }
        let id = try XCTUnwrap(t.events.list.first { $0.direction == .up }?.id)
        t.engine.cancel(id)
        try await until { t.edited.unsent.isEmpty }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(t.edited.unsent, [])
        XCTAssertEqual(t.notices.list, [])
        XCTAssertEqual(t.onServer, "a=1")
        t.edited.close()
        t.engine.close()
    }

    /// The tab is closed: nothing is sent or said any more, and the copies are removed.
    func testClosing() async throws {
        let t = try await open()
        try save("a=2", t.local)
        t.edited.close()
        t.engine.close()
        try await until(5) { !FileManager.default.fileExists(atPath: t.edited.folder.path) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: t.edited.folder.path))
        XCTAssertEqual(t.onServer, "a=1")
        XCTAssertEqual(t.notices.list, [])
    }
}

/// Against the Tests workflow's sshd (SFTP subsystem) and vsftpd; skipped elsewhere.
final class LiveFilesTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let user = "orktest"
    let password = "Test pass 1"

    func roundTrip(_ backend: FileBackend, label: String) async throws {
        let events = Events()
        let engine = FilesEngine(backend: backend, tmpRoot: tempDir("tmp"), parallel: { 3 }, onEvent: events.add)
        let home = try await engine.home()
        XCTAssertTrue(home.hasPrefix("/"), home)
        let dir = RemotePath.join(home, "orkx-\(label)-\(UUID().uuidString.prefix(6))")
        try await engine.mkdir(dir)
        // A folder with a 3 MB file, a small one and a subfolder.
        let src = tempDir("src-\(label)").appendingPathComponent("data set")
        try FileManager.default.createDirectory(at: src.appendingPathComponent("sub"), withIntermediateDirectories: true)
        var big = Data(count: 3 * 1024 * 1024)
        for i in stride(from: 0, to: big.count, by: 4096) { big[i] = UInt8(i / 4096 % 251) }
        try big.write(to: src.appendingPathComponent("big.bin"))
        try Data("привет".utf8).write(to: src.appendingPathComponent("sub/note é.txt"))
        let up = engine.upload([src], to: dir)
        events.wait(up, timeout: 60)
        let u = try XCTUnwrap(events.last(up[0]))
        XCTAssertEqual(u.state, .done, u.error ?? "")
        XCTAssertEqual(u.total, Int64(big.count) + 12)

        let listing = try await engine.list(RemotePath.join(dir, "data set"))
        XCTAssertEqual(Set(listing.map(\.name)), ["big.bin", "sub"])
        XCTAssertEqual(listing.first { $0.name == "big.bin" }?.size, Int64(big.count))
        XCTAssertEqual(listing.first { $0.name == "sub" }?.kind, .dir)
        XCTAssertEqual(try backend.stat(RemotePath.join(dir, "data set")), .dir)
        XCTAssertEqual(try backend.stat(RemotePath.join(dir, "data set/big.bin")), .file)
        XCTAssertNil(try backend.stat(RemotePath.join(dir, "nope")))

        try await engine.rename(RemotePath.join(dir, "data set/big.bin"), to: RemotePath.join(dir, "data set/big2.bin"))
        try await engine.chmod(RemotePath.join(dir, "data set/big2.bin"), mode: 0o600)
        let after = try await engine.list(RemotePath.join(dir, "data set"))
        let renamed = try XCTUnwrap(after.first { $0.name == "big2.bin" })
        if let p = renamed.perms { XCTAssertEqual(p, "-rw-------") }

        let dest = tempDir("dest-\(label)")
        let down = engine.download([(RemotePath.join(dir, "data set"), RemoteEntry(name: "data set", kind: .dir))], to: dest)
        events.wait(down, timeout: 60)
        XCTAssertEqual(events.last(down[0])?.state, .done, events.last(down[0])?.error ?? "")
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("data set/big2.bin")), big)
        XCTAssertEqual(try String(contentsOf: dest.appendingPathComponent("data set/sub/note é.txt"), encoding: .utf8), "привет")

        do {
            try await engine.mkdir(RemotePath.join(dir, "data set"))
            XCTFail("mkdir over an existing folder")
        } catch {
            XCTAssertFalse(error.filesMessage.isEmpty)
        }
        do {
            _ = try await engine.list(RemotePath.join(dir, "missing"))
            XCTFail("listing a missing folder")
        } catch {
            XCTAssertFalse(error.filesMessage.isEmpty)
        }

        try await engine.remove([(path: dir, isDir: true)])
        XCTAssertNil(try backend.stat(dir))
        engine.close()
        // The sessions are freed in the background: the test's process must not end under that
        // (OpenSSL cleans up at exit, and the freeing crashed in it now and then).
        if let sftp = backend as? SftpBackend { XCTAssertTrue(sftp.waitFreed(timeout: 10)) }
    }

    func testSftp() async throws {
        guard let port = env["ORKX_SSH_PORT"].flatMap(Int.init) else { throw XCTSkip("no test sshd") }
        let seen = Locked<HostKey?>(nil)
        let b = try await SftpBackend.connect(.init(host: "127.0.0.1", port: port, user: user, password: password)) { key in
            seen.mutate { $0 = key }
            return true
        }
        XCTAssertEqual(seen.value, b.hostKey)
        try await roundTrip(b, label: "sftp")
    }

    /// A large file goes by several connections, both ways, from a file and from bytes handed over
    /// (as in the helper); stopped halfway, an upload leaves the beginning of the file.
    func testSftpLargeFileByMoreConnections() async throws {
        guard let port = env["ORKX_SSH_PORT"].flatMap(Int.init) else { throw XCTSkip("no test sshd") }
        var opts = SftpBackend.Options(host: "127.0.0.1", port: port, user: user, password: password)
        opts.shareAfter = 0
        let b = try await SftpBackend.connect(opts) { _ in true }
        let remote = RemotePath.join(try b.home(), "orkx-large-\(UUID().uuidString.prefix(6)).bin")
        let dir = tempDir("large")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let size = 24 * 1024 * 1024 + 4321
        var data = Data(count: size)
        data.withUnsafeMutableBytes { p in
            let w = p.bindMemory(to: UInt32.self)
            for i in 0..<w.count { w[i] = UInt32(truncatingIfNeeded: i &* 2_654_435_761) }
        }
        let src = dir.appendingPathComponent("src.bin")
        try data.write(to: src)
        // Slowed down, so that the other connections are there before the file is.
        let seen = Locked<[Int64]>([])
        let slow: @Sendable (Int64) -> Void = { n in
            usleep(1000)
            seen.mutate { $0.append(n) }
        }

        try b.upload(src, to: remote, cancel: CancelFlag(), onBytes: slow)
        XCTAssertGreaterThan(b.mostShared, 1)
        XCTAssertEqual(seen.value.last, Int64(size))
        XCTAssertEqual(seen.value, seen.value.sorted())

        let back = dir.appendingPathComponent("back.bin")
        seen.mutate { $0 = [] }
        try b.download(remote, to: back, cancel: CancelFlag(), onBytes: slow)
        XCTAssertEqual(seen.value.last, Int64(size))
        XCTAssertTrue(try Data(contentsOf: back) == data)

        // Bytes handed over in pieces.
        let taken = Locked(Data(count: size))
        let into = LocalFile.handedOver(.init(
            write: { at, bytes in
                taken.mutate { $0.replaceSubrange(Int(at)..<Int(at) + bytes.count, with: bytes) }
                return nil
            },
            read: { _, _ in (Data(), nil) }))
        try b.download(remote, into: into, cancel: CancelFlag(), onBytes: slow)
        XCTAssertEqual(into.position, Int64(size))
        XCTAssertTrue(taken.value == data)
        let whole = data
        let from = LocalFile.handedOver(.init(write: { _, _ in nil }, read: { at, n in
            (whole.subdata(in: Int(at)..<min(size, Int(at) + n)), nil)
        }))
        try b.upload(from, size: Int64(size), to: remote, cancel: CancelFlag(), onBytes: slow)
        try b.download(remote, to: back, cancel: CancelFlag(), onBytes: { _ in })
        XCTAssertTrue(try Data(contentsOf: back) == data)

        // Stopped halfway.
        let flag = CancelFlag()
        XCTAssertThrowsError(try b.upload(src, to: remote, cancel: flag, onBytes: { n in
            usleep(1000)
            if n > Int64(size / 2) { flag.cancel() }
        })) { XCTAssertEqual($0 as? FilesError, .canceled) }
        try b.download(remote, to: back, cancel: CancelFlag(), onBytes: { _ in })
        let left = try Data(contentsOf: back)
        XCTAssertLessThan(left.count, size)
        XCTAssertTrue(left == data.prefix(left.count))

        // A small one, on a slow connection.
        let small = data.prefix(1_500_001)
        try small.write(to: src)
        let crawl: @Sendable (Int64) -> Void = { _ in usleep(5000) }
        try b.upload(src, to: remote, cancel: CancelFlag(), onBytes: crawl)
        try b.download(remote, to: back, cancel: CancelFlag(), onBytes: crawl)
        XCTAssertTrue(try Data(contentsOf: back) == small)

        try b.remove(remote, isDir: false)
        b.close()
        XCTAssertTrue(b.waitFreed(timeout: 10))
    }

    func testSftpRejectedKeyAndWrongPassword() async throws {
        guard let port = env["ORKX_SSH_PORT"].flatMap(Int.init) else { throw XCTSkip("no test sshd") }
        do {
            _ = try await SftpBackend.connect(.init(host: "127.0.0.1", port: port, user: user, password: password)) { _ in false }
            XCTFail("rejected key")
        } catch {
            XCTAssertEqual(error as? SshError, .hostKeyRejected)
        }
        do {
            _ = try await SftpBackend.connect(.init(host: "127.0.0.1", port: port, user: user, password: "nope")) { _ in true }
            XCTFail("wrong password")
        } catch {
            XCTAssertEqual(error as? SshError, .authFailed)
        }
    }

    func testFtpPlain() async throws {
        guard let port = env["ORKX_FTP_PORT"].flatMap(Int.init) else { throw XCTSkip("no test ftp") }
        let b = try await FtpBackend.connect(.init(host: "127.0.0.1", port: port, user: user, password: password, encryption: .none), trust: nil)
        try await roundTrip(b, label: "ftp")
    }

    func testFtpsExplicitWithCertificateCheck() async throws {
        guard let port = env["ORKX_FTP_PORT"].flatMap(Int.init) else { throw XCTSkip("no test ftp") }
        let seen = Locked<TlsCertificate?>(nil)
        let b = try await FtpBackend.connect(.init(host: "127.0.0.1", port: port, user: user, password: password, encryption: .explicit)) { cert in
            seen.mutate { $0 = cert }
            return true
        }
        let cert = try XCTUnwrap(seen.value)
        XCTAssertEqual(cert.fingerprint.count, 95) // 32 bytes as "AB:" pairs
        XCTAssertEqual(cert.subject, "orkx-test")
        XCTAssertEqual(b.certificate?.fingerprint, cert.fingerprint)
        try await roundTrip(b, label: "ftpes")

        do {
            _ = try await FtpBackend.connect(.init(host: "127.0.0.1", port: port, user: user, password: password, encryption: .explicit)) { _ in false }
            XCTFail("rejected certificate")
        } catch {
            XCTAssertEqual(error as? FtpError, .certRejected)
        }
    }

    /// With the certificate accepted, its key is pinned: a connection whose server shows another
    /// key ends in the TLS handshake — before the username and password are sent. (Here the pin
    /// is a made-up one and the password is wrong: "wrong password" would mean it was sent.)
    func testFtpsPinnedKeyIsCheckedBeforeLogin() async throws {
        guard let port = env["ORKX_FTP_PORT"].flatMap(Int.init), let ftps = env["ORKX_FTPS_PORT"].flatMap(Int.init) else {
            throw XCTSkip("no test ftp")
        }
        for (p, enc) in [(port, FtpBackend.Encryption.explicit), (ftps, FtpBackend.Encryption.implicit)] {
            var o = FtpBackend.Options(host: "127.0.0.1", port: p, user: user, password: "not the password", encryption: enc)
            o.pinnedKey = Data(repeating: 7, count: 32).base64EncodedString()
            do {
                _ = try await FtpBackend.connect(o, trust: nil)
                XCTFail("connected to a server with another key")
            } catch {
                XCTAssertEqual(error as? FtpError, .certRejected, "\(enc)")
            }
        }
        // The accepted certificate's own key lets the same server through, transfers included.
        let b = try await FtpBackend.connect(.init(host: "127.0.0.1", port: port, user: user, password: password, encryption: .explicit)) { _ in true }
        XCTAssertNotNil(b.opts.pinnedKey)
        XCTAssertEqual(b.opts.pinnedKey, b.certificate?.chain.first.flatMap { X509Info(der: $0) }?.publicKeyPin)
        try await roundTrip(b, label: "ftpes-pinned")
        // A pin can't be kept on a connection without TLS: nothing is sent.
        var plainFtp = FtpBackend.Options(host: "127.0.0.1", port: port, user: user, password: password, encryption: .none)
        plainFtp.pinnedKey = b.opts.pinnedKey
        do {
            _ = try await FtpBackend.connect(plainFtp, trust: nil)
            XCTFail("a pinned key without TLS")
        } catch {
            XCTAssertEqual(error as? FtpError, .certRejected)
        }
    }

    func testFtpsImplicit() async throws {
        guard let port = env["ORKX_FTPS_PORT"].flatMap(Int.init) else { throw XCTSkip("no test ftps") }
        let b = try await FtpBackend.connect(.init(host: "127.0.0.1", port: port, user: user, password: password, encryption: .implicit), trust: nil)
        try await roundTrip(b, label: "ftps")
    }

    /// A transfer right after an upload on the same connection: servers that want the TLS session
    /// reused refused it (522) when curl's kept session was out of date, and the transfer failed
    /// ("transfer closed with … bytes remaining"). Each round failed often enough for 30 rounds
    /// to catch it every time.
    func testFtpsTransfersAfterUpload() async throws {
        guard let ftps = env["ORKX_FTPS_PORT"].flatMap(Int.init), let ftp = env["ORKX_FTP_PORT"].flatMap(Int.init) else {
            throw XCTSkip("no test ftps")
        }
        let implicit = try await FtpBackend.connect(.init(host: "127.0.0.1", port: ftps, user: user, password: password, encryption: .implicit), trust: nil)
        let explicit = try await FtpBackend.connect(.init(host: "127.0.0.1", port: ftp, user: user, password: password, encryption: .explicit)) { _ in true }
        let content = Data("hello after upload".utf8)
        let local = tempDir("reuse")
        let small = local.appendingPathComponent("small.txt")
        try content.write(to: small)
        for (label, b) in [("ftps", implicit), ("ftpes", explicit)] {
            let dir = RemotePath.join(try b.home(), "orkx-reuse-\(label)-\(UUID().uuidString.prefix(6))")
            try b.mkdir(dir)
            for i in 0..<30 {
                let remote = RemotePath.join(dir, "f\(i).txt")
                try b.upload(small, to: remote, cancel: CancelFlag(), onBytes: { _ in })
                try b.upload(small, to: remote, cancel: CancelFlag(), onBytes: { _ in })
                let back = local.appendingPathComponent("\(label)-\(i).txt")
                try b.download(remote, to: back, cancel: CancelFlag(), onBytes: { _ in })
                XCTAssertEqual(try Data(contentsOf: back), content, "\(label) round \(i)")
                try b.remove(remote, isDir: false)
            }
            try b.remove(dir, isDir: true)
        }
    }

    func testFtpErrors() async throws {
        guard let port = env["ORKX_FTP_PORT"].flatMap(Int.init) else { throw XCTSkip("no test ftp") }
        do {
            _ = try await FtpBackend.connect(.init(host: "127.0.0.1", port: port, user: user, password: "nope", encryption: .none), trust: nil)
            XCTFail("wrong password")
        } catch {
            XCTAssertEqual(error as? FtpError, .authFailed)
        }
        do {
            _ = try await FtpBackend.connect(.init(host: "127.0.0.1", port: 1, user: user, password: password, encryption: .none), trust: nil)
            XCTFail("refused")
        } catch {
            XCTAssertEqual(error as? FtpError, .refused)
        }
    }
}
