import Foundation
import XCTest

@testable import OrkestroCore
@testable import OrkestroNet

/// Runs against a local sshd started by the Tests workflow (ORKX_SSH_PORT); skipped elsewhere.
final class SshTests: XCTestCase {
    var port: Int? { ProcessInfo.processInfo.environment["ORKX_SSH_PORT"].flatMap(Int.init) }
    let user = "orktest"
    let password = "Test pass 1"

    func testShellRoundTrip() throws {
        guard let port else { throw XCTSkip("no test sshd") }
        let conn = SshConnection()
        try conn.connect(host: "127.0.0.1", port: port, timeout: 5, password: password)
        XCTAssertTrue(conn.hostKey?.fingerprint.hasPrefix("SHA256:") ?? false)
        try conn.authenticate(user: user, password: password)
        let shell = SshShell(conn: conn)
        try shell.open(cols: 80, rows: 24)
        let got = expectation(description: "output")
        let buffer = Locked("")
        shell.onData = { d in
            buffer.mutate { $0 += String(decoding: d, as: UTF8.self) }
            if buffer.value.contains("hi-42") { got.fulfill() }
        }
        conn.queue.async { shell.run() }
        shell.write(Data("echo hi-$((40+2))\n".utf8))
        wait(for: [got], timeout: 10)
        shell.stop()
        conn.queue.sync { conn.closeNow() }
    }

    func testWrongPassword() throws {
        guard let port else { throw XCTSkip("no test sshd") }
        let conn = SshConnection()
        try conn.connect(host: "127.0.0.1", port: port, timeout: 5, password: "nope")
        XCTAssertThrowsError(try conn.authenticate(user: user, password: "nope")) { XCTAssertEqual($0 as? SshError, .authFailed) }
        conn.closeNow()
    }

    func testRefusedAndUnresolved() {
        XCTAssertThrowsError(try tcpConnect(host: "127.0.0.1", port: 1, timeout: 2)) { XCTAssertEqual($0 as? SshError, .refused("127.0.0.1")) }
        XCTAssertThrowsError(try tcpConnect(host: "no-such-host.invalid", port: 22, timeout: 2)) {
            XCTAssertEqual($0 as? SshError, .resolve("no-such-host.invalid"))
        }
    }
}

final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var v: T
    init(_ v: T) { self.v = v }
    var value: T { lock.lock(); defer { lock.unlock() }; return v }
    func mutate(_ f: (inout T) -> Void) { lock.lock(); f(&v); lock.unlock() }
}
