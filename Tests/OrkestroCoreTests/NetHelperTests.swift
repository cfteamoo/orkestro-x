import Foundation
import XCTest

@testable import OrkestroCore
@testable import OrkestroNet

/// The messages between the app and the network helper, and the local side of a transfer.
final class NetProtocolTests: XCTestCase {
    func testFramesSurviveAnyCutOfThePipe() {
        var stream = Data()
        stream.append(NetMessage.json(NetMessage.request, NetRequest(id: 7, op: .rename, path: "/a b", to: "/c")))
        stream.append(NetMessage.withId(NetMessage.cancel, 7))
        stream.append(NetMessage.frame(NetMessage.ready))
        var reader = RdpFrameReader()
        var got: [(UInt8, Data)] = []
        for byte in stream {
            reader.push(Data([byte]))
            while let m = reader.next() { got.append((m.type, m.payload)) }
        }
        XCTAssertEqual(got.map { $0.0 }, [NetMessage.request, NetMessage.cancel, NetMessage.ready])
        let r = NetMessage.decode(NetRequest.self, got[0].1)
        XCTAssertEqual(r?.id, 7)
        XCTAssertEqual(r?.op, .rename)
        XCTAssertEqual(r?.path, "/a b")
        XCTAssertEqual(r?.to, "/c")
        XCTAssertEqual(NetMessage.u32([UInt8](got[1].1), 0), 7)
        XCTAssertTrue(got[2].1.isEmpty)
    }

    func testNumbers() {
        var d = Data()
        NetMessage.appendU32(&d, 0x0102_0304)
        NetMessage.appendU64(&d, 0x0102_0304_0506_0708)
        let b = [UInt8](d)
        XCTAssertEqual(NetMessage.u32(b, 0), 0x0102_0304)
        XCTAssertEqual(NetMessage.u64(b, 4), 0x0102_0304_0506_0708)
        XCTAssertNil(NetMessage.u64(b, 5))
        XCTAssertNil(NetMessage.u32([1, 2, 3], 0))
    }

    func testErrorsKeepTheirKind() {
        let all: [FilesError] = [.canceled, .notFound("/x"), .denied("/x"), .exists("/x"), .notEmpty("/x"), .noSpace, .lost,
                                 .local("disk"), .refused("/x"), .server("550 no")]
        for e in all { XCTAssertEqual(NetError(e).filesError, e) }
        // Anything else arrives as its text.
        XCTAssertEqual(NetError(SshError.authFailed).filesError, .server(SshError.authFailed.message))
    }

    func testEntryRoundTrip() throws {
        let e = RemoteEntry(name: "файл é.txt", kind: .link, linkTo: .dir, size: 5_000_000_000,
                            mtime: Date(timeIntervalSince1970: 1_700_000_000), perms: "lrwxrwxrwx", owner: "admin")
        let data = try JSONEncoder().encode(NetEntry(e))
        XCTAssertEqual(try JSONDecoder().decode(NetEntry.self, from: data).entry, e)
    }

    func testFailureKeepsWhatTheAppNeeds() {
        XCTAssertEqual(NetFailure(SshError.hostKeyRejected).code, "hostKeyRejected")
        XCTAssertEqual(NetFailure(SshError.authFailed).code, "authFailed")
        XCTAssertEqual(NetFailure(FtpError.certRejected).code, "certRejected")
        XCTAssertTrue(NetFailure(SshError.noAnswer("")).noAnswer)
        XCTAssertTrue(NetFailure(FtpError.noAnswer).noAnswer)
        XCTAssertFalse(NetFailure(FtpError.refused).noAnswer)
    }

    func testHandedOverFileReadsInPiecesAndStartsOver() {
        let source = Data((0..<700_000).map { UInt8($0 % 253) })
        let asked = Locked<[Int64]>([])
        let file = LocalFile.handedOver(.init(
            write: { _, _ in nil },
            read: { offset, count in
                asked.mutate { $0.append(offset) }
                let from = min(Int(offset), source.count)
                return (source.subdata(in: from..<min(source.count, from + count)), nil)
            }))
        func readAll() -> Data {
            var out = Data()
            var buf = [UInt8](repeating: 0, count: 10_000)
            while true {
                let (n, err) = buf.withUnsafeMutableBytes { file.take($0.baseAddress!, $0.count) }
                XCTAssertNil(err)
                if n == 0 { break }
                out.append(contentsOf: buf[0..<n])
            }
            return out
        }
        XCTAssertNil(file.begin())
        XCTAssertEqual(readAll(), source)
        XCTAssertEqual(file.position, Int64(source.count))
        // Fetched ahead in large pieces, not one request per small read.
        XCTAssertLessThan(asked.value.count, 6)
        file.startOver()
        XCTAssertEqual(file.position, 0)
        XCTAssertEqual(readAll(), source)
    }

    func testHandedOverFileWritesAtRunningOffsetsAndReportsErrors() {
        let got = Locked<[(Int64, Int)]>([])
        let full = Locked(false)
        let file = LocalFile.handedOver(.init(
            write: { offset, bytes in
                if full.value { return "disk full" }
                got.mutate { $0.append((offset, bytes.count)) }
                return nil
            },
            read: { _, _ in (Data(), nil) }))
        let piece = [UInt8](repeating: 1, count: 1000)
        XCTAssertNil(piece.withUnsafeBytes { file.put($0.baseAddress!, 1000) })
        XCTAssertNil(piece.withUnsafeBytes { file.put($0.baseAddress!, 500) })
        XCTAssertEqual(got.value.map { $0.0 }, [0, 1000])
        XCTAssertEqual(file.position, 1500)
        full.mutate { $0 = true }
        XCTAssertEqual(piece.withUnsafeBytes { file.put($0.baseAddress!, 10) }, "disk full")
        XCTAssertEqual(file.position, 1500)
    }

    func testLocalFileOnDisk() throws {
        let dir = tempDir("localfile")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("a.bin")
        // A download that fails leaves no file; one that never began creates none.
        let never = LocalFile.writing(url)
        never.finish(ok: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let failed = LocalFile.writing(url)
        XCTAssertNil(failed.begin())
        XCTAssertNil([UInt8]([1, 2, 3]).withUnsafeBytes { failed.put($0.baseAddress!, 3) })
        failed.finish(ok: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        // One more try starts the file over.
        let w = LocalFile.writing(url)
        XCTAssertNil(w.begin())
        XCTAssertNil([UInt8]([9, 9, 9, 9]).withUnsafeBytes { w.put($0.baseAddress!, 4) })
        w.startOver()
        XCTAssertNil([UInt8]([1, 2]).withUnsafeBytes { w.put($0.baseAddress!, 2) })
        w.finish(ok: true)
        XCTAssertEqual(try Data(contentsOf: url), Data([1, 2]))
        let r = LocalFile.reading(url)
        XCTAssertNil(r.begin())
        var buf = [UInt8](repeating: 0, count: 8)
        let (n, err) = buf.withUnsafeMutableBytes { r.take($0.baseAddress!, 8) }
        XCTAssertNil(err)
        XCTAssertEqual(Array(buf[0..<n]), [1, 2])
        r.finish(ok: true)
        XCTAssertNotNil(LocalFile.reading(dir.appendingPathComponent("missing")).begin())
    }
}

/// The rules the network helper shuts itself in with (macOS; the text is built everywhere).
final class NetSandboxTests: XCTestCase {
    func testSshAndSftpReachOnlyTheServersPort() {
        let p = NetSandbox.profile(hidden: ["/data/Orkestro"], readable: ["/Applications/Orkestro.app/Contents"],
                                   home: "/Users/testuser", temp: "/private/var/folders/ab/T", port: 2222, anyPort: false)
        XCTAssertTrue(p.hasPrefix("(version 1)\n(allow default)\n"))
        XCTAssertTrue(p.contains("(deny network*)\n(allow network-outbound (remote tcp \"*:2222\") (literal \"/private/var/run/mDNSResponder\"))"))
        XCTAssertFalse(p.contains("*:*"))
        XCTAssertFalse(p.contains("udp"))
    }

    func testFtpReachesAnyPortButStillCannotListen() {
        let p = NetSandbox.profile(hidden: [], readable: [], home: nil, temp: nil, port: 21, anyPort: true)
        XCTAssertTrue(p.contains("(deny network*)\n(allow network-outbound (remote tcp \"*:*\")"))
        XCTAssertFalse(p.contains("network-inbound"))
        XCTAssertFalse(p.contains("network-bind"))
    }

    func testNothingOfTheUsersIsReadableAndNothingIsWritable() {
        let p = NetSandbox.profile(hidden: ["/data/Orkestro", "relative"], readable: ["/Applications/Orkestro.app/Contents"],
                                   home: "/Users/testuser", temp: "/private/var/folders/ab/T", port: 22, anyPort: false)
        XCTAssertTrue(p.contains("(deny file-write*)\n(allow file-write* (literal \"/dev/null\") (literal \"/dev/dtracehelper\"))\n"))
        let deny = try? XCTUnwrap(p.components(separatedBy: "\n").first { $0.hasPrefix("(deny file-read*") })
        for folder in ["/data/Orkestro", "/Users/testuser", "/private/var/folders/ab/T", "/Users", "/Volumes", "/private/tmp",
                       "/Library/Keychains"] {
            XCTAssertTrue(deny?.contains("(subpath \"\(folder)\")") ?? false, folder)
        }
        // Not a full path: left out, never a rule that could match something else.
        XCTAssertFalse(p.contains("relative"))
        // Open again, after the closing rule: the helper's own program and libraries.
        let allow = "(allow file-read* (subpath \"/Applications/Orkestro.app/Contents\") (literal \"/Users/testuser/.CFUserTextEncoding\"))"
        XCTAssertTrue(p.contains(allow))
        XCTAssertLessThan(p.range(of: "(deny file-read*")!.lowerBound, p.range(of: allow)!.lowerBound)
        for rule in ["(deny process-exec*)", "(deny process-fork)", "(deny appleevent-send)", "(deny lsopen)",
                     "com.apple.SecurityServer", "com.apple.pasteboard.1"] {
            XCTAssertTrue(p.contains(rule), rule)
        }
    }

    func testPathsAreQuoted() {
        XCTAssertEqual(NetSandbox.quoted("/a \"b\" \\c"), "\"/a \\\"b\\\" \\\\c\"")
        let p = NetSandbox.profile(hidden: ["/x\") (allow default"], readable: [], home: nil, temp: nil, port: 22, anyPort: false)
        XCTAssertTrue(p.contains("(subpath \"/x\\\") (allow default\")"))
    }

    func testOwnFoldersInsideAnAppAndOutside() throws {
        let dir = tempDir("own")
        let helpers = dir.appendingPathComponent("Demo.app/Contents/Helpers")
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        let exe = helpers.appendingPathComponent("tool")
        try Data().write(to: exe)
        let real = NetSandbox.realPath(dir.path)
        XCTAssertEqual(NetSandbox.ownFolders(executable: exe.path), [real + "/Demo.app/Contents"])
        let plain = dir.appendingPathComponent("tool")
        try Data().write(to: plain)
        XCTAssertEqual(NetSandbox.ownFolders(executable: plain.path), [real])
        // A folder that is not there yet keeps its name under its real parent.
        XCTAssertEqual(NetSandbox.realPath(dir.path + "/missing"), real + "/missing")
    }
}

/// SSH, SFTP and FTP through the real helper process, against the test servers of the Tests
/// workflow; skipped elsewhere.
extension LiveFilesTests {
    /// The helper built next to the tests.
    func helper() throws -> URL {
        var dirs = [Bundle.main.bundleURL, URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()]
        if let e = Bundle.main.executableURL { dirs.append(e.deletingLastPathComponent()) }
        #if os(macOS)
        // Not on Linux: Bundle.allBundles crashes there off the main thread.
        for b in Bundle.allBundles where b.bundlePath.hasSuffix(".xctest") { dirs.append(b.bundleURL.deletingLastPathComponent()) }
        #endif
        for d in dirs {
            let u = d.appendingPathComponent("orkestro-ssh-ftp-helper")
            if FileManager.default.isExecutableFile(atPath: u.path) { return u }
        }
        XCTFail("orkestro-ssh-ftp-helper not found in \(dirs.map { $0.path })")
        throw XCTSkip("no helper")
    }

    func start(_ kind: NetStart.Kind, port: Int, password: String? = nil, encryption: String? = nil, certCheck: Bool = false) -> NetStart {
        NetStart(kind: kind, host: "127.0.0.1", port: port, user: user, password: password ?? self.password,
                 encryption: encryption, certCheck: certCheck, timeout: 10, lang: "en",
                 // As the app asks: shut in before connecting (on Linux there is no such sandbox).
                 hidden: [tempDir("hidden").path])
    }

    func testSftpThroughTheHelper() async throws {
        guard let port = env["ORKX_SSH_PORT"].flatMap(Int.init) else { throw XCTSkip("no test sshd") }
        let seen = Locked<HostKey?>(nil)
        let b = try await RemoteBackend.connect(executable: try helper(), start: start(.sftp, port: port), trustKey: { key in
            seen.mutate { $0 = key }
            return true
        })
        XCTAssertTrue(seen.value?.fingerprint.hasPrefix("SHA256:") ?? false)
        try await roundTrip(b, label: "helper-sftp")
        b.close()
        // Closed: nothing waits, calls end at once.
        XCTAssertThrowsError(try b.home()) { XCTAssertEqual($0 as? FilesError, .lost) }
    }

    func testFtpThroughTheHelper() async throws {
        guard let port = env["ORKX_FTP_PORT"].flatMap(Int.init) else { throw XCTSkip("no test ftp") }
        let b = try await RemoteBackend.connect(executable: try helper(), start: start(.ftp, port: port, encryption: "none"),
                                                trustKey: { _ in true })
        try await roundTrip(b, label: "helper-ftp")
        b.close()
    }

    func testFtpsCertificateIsShownToTheApp() async throws {
        guard let port = env["ORKX_FTP_PORT"].flatMap(Int.init) else { throw XCTSkip("no test ftp") }
        let seen = Locked<TlsCertificate?>(nil)
        let b = try await RemoteBackend.connect(
            executable: try helper(), start: start(.ftp, port: port, encryption: "explicit", certCheck: true),
            trustKey: { _ in true },
            trustCertificate: { cert in
                seen.mutate { $0 = cert }
                return true
            })
        let cert = try XCTUnwrap(seen.value)
        XCTAssertEqual(cert.fingerprint.count, 95)
        XCTAssertEqual(cert.subject, "orkx-test")
        try await roundTrip(b, label: "helper-ftpes")
        b.close()

        do {
            _ = try await RemoteBackend.connect(
                executable: try helper(), start: start(.ftp, port: port, encryption: "explicit", certCheck: true),
                trustKey: { _ in true }, trustCertificate: { _ in false })
            XCTFail("rejected certificate")
        } catch {
            XCTAssertEqual((error as? NetFailure)?.code, "certRejected")
        }
    }

    func testRejectedKeyWrongPasswordAndNoServer() async throws {
        guard let port = env["ORKX_SSH_PORT"].flatMap(Int.init) else { throw XCTSkip("no test sshd") }
        let exe = try helper()
        do {
            _ = try await RemoteBackend.connect(executable: exe, start: start(.sftp, port: port), trustKey: { _ in false })
            XCTFail("rejected key")
        } catch {
            XCTAssertEqual((error as? NetFailure)?.code, "hostKeyRejected")
        }
        do {
            _ = try await RemoteBackend.connect(executable: exe, start: start(.sftp, port: port, password: "nope"), trustKey: { _ in true })
            XCTFail("wrong password")
        } catch {
            XCTAssertEqual((error as? NetFailure)?.code, "authFailed")
            XCTAssertEqual((error as? NetFailure)?.noAnswer, false)
        }
        do {
            try await RemoteShell().connect(executable: exe, start: start(.ssh, port: port, password: "nope")) { _ in true }
            XCTFail("wrong password, shell")
        } catch {
            XCTAssertEqual((error as? NetFailure)?.code, "authFailed")
        }
        do {
            // Nothing listens on port 1.
            _ = try await RemoteBackend.connect(executable: exe, start: start(.sftp, port: 1), trustKey: { _ in true })
            XCTFail("no server")
        } catch {
            XCTAssertEqual((error as? NetFailure)?.noAnswer, false)
            XCTAssertNil((error as? NetFailure)?.code)
        }
        do {
            _ = try await RemoteBackend.connect(executable: URL(fileURLWithPath: "/nonexistent/helper"),
                                                start: start(.sftp, port: port), trustKey: { _ in true })
            XCTFail("no helper")
        } catch {
            XCTAssertNotNil(error as? NetFailure)
        }
    }

    func testShellThroughTheHelper() async throws {
        guard let port = env["ORKX_SSH_PORT"].flatMap(Int.init) else { throw XCTSkip("no test sshd") }
        let shell = RemoteShell()
        let seen = Locked<HostKey?>(nil)
        try await shell.connect(executable: try helper(), start: start(.ssh, port: port)) { key in
            seen.mutate { $0 = key }
            return true
        }
        XCTAssertTrue(seen.value?.fingerprint.hasPrefix("SHA256:") ?? false)
        let got = expectation(description: "output")
        let closed = expectation(description: "closed")
        let buffer = Locked("")
        let done = Locked(false)
        // Set after the connection is made: what the server sent meanwhile is not lost.
        shell.onData = { d in
            buffer.mutate { $0 += String(decoding: d, as: UTF8.self) }
            if buffer.value.contains("hi-42") && !done.value {
                done.mutate { $0 = true }
                got.fulfill()
            }
        }
        shell.onClose = { reason in
            XCTAssertNil(reason)
            closed.fulfill()
        }
        shell.resize(cols: 100, rows: 30)
        shell.write(Data("echo hi-$((40+2))\n".utf8))
        await fulfillment(of: [got], timeout: 15)
        // The shell ends on its own: the app hears of it, with no error.
        shell.write(Data("exit\n".utf8))
        await fulfillment(of: [closed], timeout: 15)
        shell.stop()
    }

    /// The output goes no faster than it is shown: with nothing shown the helper stops at its
    /// limit, Ctrl+C still gets through, and little is left to show after it.
    func testOutputWaitsUntilItIsShown() async throws {
        guard let port = env["ORKX_SSH_PORT"].flatMap(Int.init) else { throw XCTSkip("no test sshd") }
        let shell = RemoteShell()
        try await shell.connect(executable: try helper(), start: start(.ssh, port: port)) { _ in true }
        let count = Locked(0)
        let tail = Locked("")
        let showing = Locked(true)
        shell.onData = { d in
            count.mutate { $0 += d.count }
            tail.mutate { $0 = String(($0 + String(decoding: d, as: UTF8.self)).suffix(4000)) }
            if showing.value { shell.shown(d.count) }
        }
        func until(_ seconds: Double, _ done: () -> Bool) async throws -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { if done() { return true }; try await Task.sleep(nanoseconds: 5_000_000) }
            return false
        }
        // Shown at once, as much as it likes: many times the limit goes through.
        shell.write(Data("head -c 5000000 /dev/zero | tr '\\0' 'x'; echo; echo all-$((40+2))\n".utf8))
        let all = try await until(30) { tail.value.contains("all-42") }
        XCTAssertTrue(all)
        XCTAssertGreaterThan(count.value, 5_000_000)

        // Nothing is shown any more: the flood stops at the limit.
        showing.mutate { $0 = false }
        let before = count.value
        shell.write(Data("yes flood\n".utf8))
        let filled = try await until(10) { count.value - before >= RemoteShell.maxUnshown - 64 * 1024 }
        XCTAssertTrue(filled)
        try await Task.sleep(nanoseconds: 700_000_000)
        let held = count.value - before
        XCTAssertLessThanOrEqual(held, RemoteShell.maxUnshown + 64 * 1024)

        // Ctrl+C reaches the server meanwhile; then everything is shown.
        shell.write(Data([3]))
        try await Task.sleep(nanoseconds: 300_000_000)
        showing.mutate { $0 = true }
        shell.shown(held)
        shell.write(Data("echo end-$((40+2))\n".utf8))
        let end = try await until(10) { tail.value.contains("end-42") }
        XCTAssertTrue(end)
        XCTAssertLessThan(count.value - before - held, 1_000_000, "still to be shown after Ctrl+C")
        shell.stop()
    }

    func testTransfersThroughTheHelper() async throws {
        guard let port = env["ORKX_SSH_PORT"].flatMap(Int.init) else { throw XCTSkip("no test sshd") }
        let b = try await RemoteBackend.connect(executable: try helper(), start: start(.sftp, port: port), trustKey: { _ in true })
        defer { b.close() }
        let home = try b.home()
        let dir = tempDir("helper-transfers")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let remote = RemotePath.join(home, "orkx-helper-\(UUID().uuidString.prefix(6)).bin")

        // A file that is not there: an error of the right kind, and no local file is left.
        let missing = dir.appendingPathComponent("missing.bin")
        XCTAssertThrowsError(try b.download(remote, to: missing, cancel: CancelFlag(), onBytes: { _ in })) {
            XCTAssertEqual($0 as? FilesError, .notFound(remote))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
        // A local file that is not there.
        XCTAssertThrowsError(try b.upload(missing, to: remote, cancel: CancelFlag(), onBytes: { _ in })) {
            guard case .local? = $0 as? FilesError else { return XCTFail("\($0)") }
        }

        // An empty file and a file of an odd size, both ways; progress ends at the size.
        for size in [0, 1_300_001] {
            let src = dir.appendingPathComponent("src-\(size)")
            let data = Data((0..<size).map { UInt8($0 % 251) })
            try data.write(to: src)
            let up = Locked<Int64>(-1)
            try b.upload(src, to: remote, cancel: CancelFlag(), onBytes: { n in up.mutate { $0 = n } })
            XCTAssertEqual(up.value, Int64(size))
            let back = dir.appendingPathComponent("back-\(size)")
            // Something longer is already there: the download replaces it.
            try Data(count: size + 10).write(to: back)
            let down = Locked<Int64>(-1)
            try b.download(remote, to: back, cancel: CancelFlag(), onBytes: { n in down.mutate { $0 = n } })
            XCTAssertEqual(down.value, Int64(size))
            XCTAssertEqual(try Data(contentsOf: back), data)
        }

        // Cancelled before it starts: nothing is left behind.
        let flag = CancelFlag()
        flag.cancel()
        let never = dir.appendingPathComponent("never.bin")
        XCTAssertThrowsError(try b.download(remote, to: never, cancel: flag, onBytes: { _ in })) {
            XCTAssertEqual($0 as? FilesError, .canceled)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: never.path))
        try b.remove(remote, isDir: false)
        XCTAssertNil(try b.stat(remote))
    }
}
