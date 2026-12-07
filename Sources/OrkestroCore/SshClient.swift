import CLibSSH2
import Crypto
import Foundation

#if canImport(Glibc)
import Glibc
let sockStream = Int32(SOCK_STREAM.rawValue)
#else
import Darwin
let sockStream = SOCK_STREAM
#endif

public enum SshError: Error, Equatable {
    /// The server never answered (timeout, no route) — worth one more try after a fresh VPN.
    case noAnswer(String)
    case refused(String)
    case resolve(String)
    case handshake(String)
    case authFailed
    case hostKeyRejected
    case channel(String)
    case sftp(String)
    case closed

    public var message: String {
        switch self {
        case .noAnswer(let s): return L.t("errors.timeout") + (s.isEmpty ? "" : " (\(s))")
        case .refused: return L.t("errors.refused")
        case .resolve: return L.t("errors.dns")
        case .handshake(let s): return L.t("errors.ssh", s)
        case .authFailed: return L.t("errors.auth")
        case .hostKeyRejected: return L.t("trust.declined")
        case .channel(let s): return L.t("errors.ssh", s)
        case .sftp(let s): return s
        case .closed: return L.t("session.ended")
        }
    }

    public var noAnswer: Bool { if case .noAnswer = self { return true }; return false }
}

/// TCP connect with a timeout; returns a blocking socket.
public func tcpConnect(host: String, port: Int, timeout: TimeInterval) throws -> Int32 {
    ProcessSignals.ignoreBrokenPipe()
    var hints = addrinfo()
    hints.ai_family = AF_UNSPEC
    hints.ai_socktype = sockStream
    var res: UnsafeMutablePointer<addrinfo>?
    let rc = getaddrinfo(host, String(port), &hints, &res)
    guard rc == 0, let first = res else { throw SshError.resolve(host) }
    defer { freeaddrinfo(res) }
    var lastError = SshError.noAnswer("")
    var ai: UnsafeMutablePointer<addrinfo>? = first
    while let a = ai {
        ai = a.pointee.ai_next
        let fd = socket(a.pointee.ai_family, a.pointee.ai_socktype, a.pointee.ai_protocol)
        if fd < 0 { continue }
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        var r = connect(fd, a.pointee.ai_addr, a.pointee.ai_addrlen)
        if r != 0 && errno == EINPROGRESS {
            var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let n = poll(&p, 1, Int32(timeout * 1000))
            if n == 1 {
                var err: Int32 = 0
                var len = socklen_t(MemoryLayout<Int32>.size)
                getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
                r = err == 0 ? 0 : -1
                errno = err
            } else {
                r = -1
                errno = ETIMEDOUT
            }
        }
        if r == 0 {
            _ = fcntl(fd, F_SETFL, flags)
            var one: Int32 = 1
            setsockopt(fd, Int32(IPPROTO_TCP), TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
            return fd
        }
        let e = errno
        close(fd)
        lastError = e == ECONNREFUSED ? .refused(host) : .noAnswer(String(cString: strerror(e)))
    }
    throw lastError
}

/// Does anything answer at this address and port? Throws what a connection would throw
/// (.resolve, .refused, .noAnswer). The app asks this before it asks the user for a username
/// and password: there is no point in typing them for a server that is not there.
public func checkReachable(host: String, port: Int, timeout: TimeInterval) throws {
    let fd = try tcpConnect(host: host, port: port, timeout: timeout)
    _ = close(fd)
}

/// Keyboard-interactive answers: every prompt gets the password (what OpenSSH users expect).
final class KbdBox {
    let password: String
    init(_ p: String) { password = p }
}

private let kbdCallback: @convention(c) (
    UnsafePointer<CChar>?, Int32, UnsafePointer<CChar>?, Int32, Int32,
    UnsafePointer<LIBSSH2_USERAUTH_KBDINT_PROMPT>?, UnsafeMutablePointer<LIBSSH2_USERAUTH_KBDINT_RESPONSE>?,
    UnsafeMutablePointer<UnsafeMutableRawPointer?>?
) -> Void = { _, _, _, _, count, _, responses, abstract in
    guard let responses, let raw = abstract?.pointee else { return }
    let box = Unmanaged<KbdBox>.fromOpaque(raw).takeUnretainedValue()
    for i in 0..<Int(count) {
        let s = strdup(box.password)
        responses[i].text = s
        responses[i].length = UInt32(strlen(s!))
    }
}

/// Server identity as OpenSSH shows it.
public struct HostKey: Equatable, Sendable {
    public var type: String
    /// "SHA256:base64" without padding.
    public var fingerprint: String
}

/// One SSH connection (libssh2). All libssh2 calls run on its own serial queue.
public final class SshConnection: @unchecked Sendable {
    public let queue: DispatchQueue
    /// The socket. abort() runs on another thread than the connection's queue, so the descriptor
    /// is read and changed under a lock: abort() must never shut down a descriptor that
    /// closeNow() has closed meanwhile (the number may already belong to another connection).
    private let fdLock = NSLock()
    private var socketFd: Int32 = -1
    var fd: Int32 {
        fdLock.lock()
        defer { fdLock.unlock() }
        return socketFd
    }
    private(set) var session: OpaquePointer?
    private var kbd: Unmanaged<KbdBox>?
    public private(set) var hostKey: HostKey?

    static let initOnce: Void = { _ = libssh2_init(0) }()

    public init(label: String = "ssh") {
        _ = SshConnection.initOnce
        queue = DispatchQueue(label: "orkestro-x.\(label)")
    }

    deinit { closeNow() }

    /// TCP + SSH handshake; then `verify` decides on the host key (false = reject).
    public func connect(host: String, port: Int, timeout: TimeInterval, password: String) throws {
        let s = try tcpConnect(host: host, port: port, timeout: timeout)
        fdLock.lock()
        socketFd = s
        fdLock.unlock()
        kbd = Unmanaged.passRetained(KbdBox(password))
        session = libssh2_session_init_ex(nil, nil, nil, kbd!.toOpaque())
        guard let session else { throw SshError.handshake("init") }
        libssh2_session_set_blocking(session, 1)
        libssh2_session_set_timeout(session, Int(timeout * 1000))
        let rc = libssh2_session_handshake(session, libssh2_socket_t(fd))
        if rc != 0 { throw rc == LIBSSH2_ERROR_TIMEOUT ? SshError.noAnswer("") : SshError.handshake(lastError()) }
        libssh2_session_set_timeout(session, 0)
        libssh2_keepalive_config(session, 1, 30)
        hostKey = Self.readHostKey(session)
    }

    /// Longest wait of one blocking call (0 = forever). File connections use it so a dead
    /// server ends an operation instead of hanging.
    public func setTimeout(_ seconds: TimeInterval) {
        if let session { libssh2_session_set_timeout(session, Int(seconds * 1000)) }
    }

    /// Unblock a call that waits on the network (from another thread); the connection is dead after it.
    public func abort() {
        fdLock.lock()
        if socketFd >= 0 { shutdown(socketFd, Int32(SHUT_RDWR)) }
        fdLock.unlock()
    }

    static func readHostKey(_ session: OpaquePointer) -> HostKey? {
        var len = 0
        var type: Int32 = 0
        guard libssh2_session_hostkey(session, &len, &type) != nil,
            let hash = libssh2_hostkey_hash(session, LIBSSH2_HOSTKEY_HASH_SHA256)
        else { return nil }
        let data = Data(bytes: hash, count: 32)
        var b64 = data.base64EncodedString()
        while b64.hasSuffix("=") { b64.removeLast() }
        let names: [Int32: String] = [
            LIBSSH2_HOSTKEY_TYPE_RSA: "ssh-rsa", LIBSSH2_HOSTKEY_TYPE_DSS: "ssh-dss",
            LIBSSH2_HOSTKEY_TYPE_ECDSA_256: "ecdsa-sha2-nistp256", LIBSSH2_HOSTKEY_TYPE_ECDSA_384: "ecdsa-sha2-nistp384",
            LIBSSH2_HOSTKEY_TYPE_ECDSA_521: "ecdsa-sha2-nistp521", LIBSSH2_HOSTKEY_TYPE_ED25519: "ssh-ed25519"
        ]
        return HostKey(type: names[type] ?? "unknown", fingerprint: "SHA256:" + b64)
    }

    /// Password, then keyboard-interactive with the same password.
    public func authenticate(user: String, password: String) throws {
        guard let session else { throw SshError.closed }
        let methods = libssh2_userauth_list(session, user, UInt32(user.utf8.count)).map { String(cString: $0) } ?? ""
        if libssh2_userauth_authenticated(session) != 0 { return }
        var rc: Int32 = -1
        if methods.contains("password") {
            rc = libssh2_userauth_password_ex(session, user, UInt32(user.utf8.count), password, UInt32(password.utf8.count), nil)
        }
        if rc != 0 && methods.contains("keyboard-interactive") {
            rc = libssh2_userauth_keyboard_interactive_ex(session, user, UInt32(user.utf8.count), kbdCallback)
        }
        if rc != 0 { throw SshError.authFailed }
    }

    func lastError() -> String {
        guard let session else { return "" }
        var msg: UnsafeMutablePointer<CChar>?
        var len: Int32 = 0
        libssh2_session_last_error(session, &msg, &len, 0)
        return msg.map { String(cString: $0) } ?? ""
    }

    public func closeNow() {
        if let session {
            libssh2_session_disconnect_ex(session, SSH_DISCONNECT_BY_APPLICATION, "bye", "")
            libssh2_session_free(session)
            self.session = nil
        }
        fdLock.lock()
        let s = socketFd
        socketFd = -1
        fdLock.unlock()
        if s >= 0 { close(s) }
        kbd?.release()
        kbd = nil
    }
}

// The shell's loop sleeps in poll() until there is something to do. Besides the socket it watches
// a pipe: write(), resize() and stop() put a byte into it from other threads, which wakes the loop
// at once. (These three are free functions: inside SshShell, `write` is the shell's own method.)

/// A pipe for waking the loop: (read end, write end), both non-blocking; nil if none can be made.
private func makeWakePipe() -> (Int32, Int32)? {
    var fds: [Int32] = [-1, -1]
    guard pipe(&fds) == 0 else { return nil }
    for fd in fds {
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    }
    return (fds[0], fds[1])
}

/// One byte into the pipe. A full pipe means the loop is about to wake anyway.
private func signalWake(_ fd: Int32) {
    guard fd >= 0 else { return }
    var one: UInt8 = 1
    _ = write(fd, &one, 1)
}

/// Empty the pipe, so that the next poll() sleeps again.
private func drainWake(_ fd: Int32) {
    guard fd >= 0 else { return }
    var buf = [UInt8](repeating: 0, count: 64)
    while read(fd, &buf, buf.count) > 0 {}
}

private func closeDescriptor(_ fd: Int32) {
    if fd >= 0 { _ = close(fd) }
}

/// An interactive shell with a pty. Data arrives on `onData` (on the connection queue).
public final class SshShell: @unchecked Sendable {
    public let conn: SshConnection
    private var channel: OpaquePointer?
    private let lock = NSLock()
    private var outbox: [Data] = []
    private var pendingSize: (Int, Int)?
    /// Wakes the loop from another thread (-1: no pipe could be made, the loop then looks every 30 ms).
    private let wakeRead: Int32
    private let wakeWrite: Int32
    /// How many times the loop has gone round (for the test that an idle shell sleeps).
    private var turns = 0
    var loopTurns: Int {
        lock.lock()
        defer { lock.unlock() }
        return turns
    }
    /// Set by run() on the connection's queue and by stop() on another thread: under `lock`.
    private var running = false
    private var stopRequested = false
    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    public var onData: (@Sendable (Data) -> Void)?
    public var onClose: (@Sendable (String?) -> Void)?

    public init(conn: SshConnection) {
        self.conn = conn
        let made = makeWakePipe()
        wakeRead = made?.0 ?? -1
        wakeWrite = made?.1 ?? -1
    }

    deinit {
        closeDescriptor(wakeRead)
        closeDescriptor(wakeWrite)
    }

    /// Open the channel, request the pty and start the shell (blocking; call on conn.queue).
    public func open(cols: Int, rows: Int, term: String = "xterm-256color") throws {
        guard let session = conn.session else { throw SshError.closed }
        channel = libssh2_channel_open_ex(
            session, "session", 7, UInt32(2 * 1024 * 1024), 32768, nil, 0)
        guard let channel else { throw SshError.channel(conn.lastError()) }
        _ = libssh2_channel_setenv_ex(channel, "LANG", 4, "en_US.UTF-8", 11)
        if libssh2_channel_request_pty_ex(channel, term, UInt32(term.utf8.count), nil, 0, Int32(cols), Int32(rows), 0, 0) != 0 {
            throw SshError.channel(conn.lastError())
        }
        if libssh2_channel_process_startup(channel, "shell", 5, nil, 0) != 0 {
            throw SshError.channel(conn.lastError())
        }
    }

    public func write(_ data: Data) {
        lock.lock()
        outbox.append(data)
        lock.unlock()
        signalWake(wakeWrite)
    }

    public func resize(cols: Int, rows: Int) {
        lock.lock()
        pendingSize = (cols, rows)
        lock.unlock()
        signalWake(wakeWrite)
    }

    /// The read/write loop (non-blocking libssh2 + poll). Runs on conn.queue until closed.
    /// It sleeps until the server sends something, a key is typed, the window is resized or
    /// the shell is stopped — and wakes by itself only for the keepalive, every 10 seconds.
    /// (It used to look every 30 ms, 33 times a second for every open tab.)
    public func run() {
        guard let session = conn.session, let channel else { return }
        libssh2_session_set_blocking(session, 0)
        // stop() before the loop has started still stops it.
        lock.lock()
        running = !stopRequested
        lock.unlock()
        var buf = [CChar](repeating: 0, count: 32768)
        var lastKeepalive = Date()
        var closeReason: String?
        loop: while isRunning {
            // libssh2 may have something of its own left to send (a window adjustment, a new
            // key): then the socket becoming writable is a reason to wake too.
            var events = Int16(POLLIN)
            if libssh2_session_block_directions(session) & LIBSSH2_SESSION_BLOCK_OUTBOUND != 0 { events |= Int16(POLLOUT) }
            var fds = [pollfd(fd: conn.fd, events: events, revents: 0), pollfd(fd: wakeRead, events: Int16(POLLIN), revents: 0)]
            let untilKeepalive = 10 - Date().timeIntervalSince(lastKeepalive)
            let timeout: Int32 = wakeRead >= 0 ? Int32(max(0, min(10, untilKeepalive)) * 1000) + 1 : 30
            _ = poll(&fds, 2, timeout)
            drainWake(wakeRead)
            lock.lock()
            turns += 1
            lock.unlock()
            // Read everything available.
            while true {
                let n = libssh2_channel_read_ex(channel, 0, &buf, buf.count)
                if n > 0 {
                    let d = buf.withUnsafeBytes { Data($0.prefix(n)) }
                    onData?(d)
                } else if n == Int(LIBSSH2_ERROR_EAGAIN) {
                    break
                } else if n < 0 {
                    closeReason = conn.lastError()
                    break loop
                } else {
                    break
                }
            }
            if libssh2_channel_eof(channel) != 0 { break }
            lock.lock()
            let out = outbox
            outbox.removeAll()
            let size = pendingSize
            pendingSize = nil
            lock.unlock()
            if let (c, r) = size {
                while libssh2_channel_request_pty_size_ex(channel, Int32(c), Int32(r), 0, 0) == LIBSSH2_ERROR_EAGAIN { usleep(1000) }
            }
            for d in out {
                var offset = 0
                let bytes = [UInt8](d)
                while offset < bytes.count && isRunning {
                    let n = bytes.withUnsafeBufferPointer { ptr -> Int in
                        ptr.baseAddress!.advanced(by: offset).withMemoryRebound(to: CChar.self, capacity: bytes.count - offset) {
                            libssh2_channel_write_ex(channel, 0, $0, bytes.count - offset)
                        }
                    }
                    if n > 0 { offset += n } else if n == Int(LIBSSH2_ERROR_EAGAIN) { usleep(1000) } else { closeReason = conn.lastError(); break loop }
                }
            }
            if Date().timeIntervalSince(lastKeepalive) > 10 {
                var next: Int32 = 0
                _ = libssh2_keepalive_send(session, &next)
                lastKeepalive = Date()
            }
        }
        lock.lock()
        let wasRunning = running
        running = false
        lock.unlock()
        libssh2_session_set_blocking(session, 1)
        libssh2_channel_free(channel)
        self.channel = nil
        if wasRunning { onClose?(closeReason) }
    }

    public func stop() {
        lock.lock()
        stopRequested = true
        running = false
        lock.unlock()
        signalWake(wakeWrite)
    }
}
