import Foundation

#if canImport(Glibc)
import Glibc
public let sockStream = Int32(SOCK_STREAM.rawValue)
#else
import Darwin
public let sockStream = SOCK_STREAM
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

/// Server identity as OpenSSH shows it.
public struct HostKey: Equatable, Sendable {
    public var type: String
    /// "SHA256:base64" without padding.
    public var fingerprint: String

    public init(type: String, fingerprint: String) {
        self.type = type
        self.fingerprint = fingerprint
    }
}
