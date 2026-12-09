import CLibSSH2
import Foundation
import OrkestroCore

#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// SFTP status codes (libssh2_sftp.h LIBSSH2_FX_*).
private enum FX {
    static let noSuchFile: UInt = 2
    static let permissionDenied: UInt = 3
    static let failure: UInt = 4
    static let noSuchPath: UInt = 10
    static let fileAlreadyExists: UInt = 11
    static let writeProtect: UInt = 12
    static let noSpace: UInt = 14
    static let quotaExceeded: UInt = 15
    static let dirNotEmpty: UInt = 18
}

private let sIFMT: UInt = 0o170000
private let sIFDIR: UInt = 0o040000
private let sIFLNK: UInt = 0o120000
private let chunk = 256 * 1024

/// `close` inside a type with a close() method needs a name of its own.
private func posixClose(_ fd: Int32) { _ = close(fd) }

/// One SSH connection with an SFTP channel on it. Not thread-safe: the owner serializes calls.
final class SftpLink: @unchecked Sendable {
    let conn: SshConnection
    private(set) var sftp: OpaquePointer?

    init(conn: SshConnection) { self.conn = conn }

    /// After connect + authenticate: start the SFTP subsystem.
    func start(timeout: TimeInterval) throws {
        guard let session = conn.session else { throw SshError.closed }
        conn.setTimeout(timeout)
        sftp = libssh2_sftp_init(session)
        if sftp == nil { throw FilesError.server(L.t("files.err.noSftp")) }
    }

    func close() {
        if let sftp { libssh2_sftp_shutdown(sftp) }
        sftp = nil
        conn.closeNow()
    }

    /// The error of the last failed call. Session-level errors mean the connection is gone.
    func error(_ path: String) -> Error {
        guard let session = conn.session else { return FilesError.lost }
        let code = libssh2_session_last_errno(session)
        if code == LIBSSH2_ERROR_SFTP_PROTOCOL, let sftp {
            switch libssh2_sftp_last_error(sftp) {
            case FX.noSuchFile, FX.noSuchPath: return FilesError.notFound(path)
            case FX.permissionDenied, FX.writeProtect: return FilesError.denied(path)
            case FX.fileAlreadyExists: return FilesError.exists(path)
            case FX.dirNotEmpty: return FilesError.notEmpty(path)
            case FX.noSpace, FX.quotaExceeded: return FilesError.noSpace
            default: return FilesError.refused(path)
            }
        }
        if code == LIBSSH2_ERROR_TIMEOUT || code == LIBSSH2_ERROR_SOCKET_SEND || code == LIBSSH2_ERROR_SOCKET_RECV
            || code == LIBSSH2_ERROR_SOCKET_DISCONNECT || code == LIBSSH2_ERROR_SOCKET_TIMEOUT
            || code == LIBSSH2_ERROR_SOCKET_NONE || code == LIBSSH2_ERROR_CHANNEL_CLOSED || code == LIBSSH2_ERROR_CHANNEL_EOF_SENT
        {
            return FilesError.lost
        }
        let text = conn.lastError()
        return FilesError.server(text.isEmpty ? L.t("files.err.failed", path) : text)
    }

    private func s() throws -> OpaquePointer {
        guard let sftp else { throw FilesError.lost }
        return sftp
    }

    func realpath(_ path: String) throws -> String {
        let sftp = try s()
        var buf = [CChar](repeating: 0, count: 4096)
        let n = libssh2_sftp_symlink_ex(sftp, path, UInt32(path.utf8.count), &buf, UInt32(buf.count), LIBSSH2_SFTP_REALPATH)
        if n < 0 { throw error(path) }
        return String(decoding: buf.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    func attrs(_ path: String, follow: Bool = true) throws -> LIBSSH2_SFTP_ATTRIBUTES {
        let sftp = try s()
        var a = LIBSSH2_SFTP_ATTRIBUTES()
        let rc = libssh2_sftp_stat_ex(sftp, path, UInt32(path.utf8.count), follow ? LIBSSH2_SFTP_STAT : LIBSSH2_SFTP_LSTAT, &a)
        if rc != 0 { throw error(path) }
        return a
    }

    func list(_ path: String) throws -> [RemoteEntry] {
        let sftp = try s()
        guard let h = libssh2_sftp_open_ex(sftp, path, UInt32(path.utf8.count), 0, 0, LIBSSH2_SFTP_OPENDIR) else {
            throw error(path)
        }
        defer { libssh2_sftp_close_handle(h) }
        var out: [RemoteEntry] = []
        var name = [CChar](repeating: 0, count: 4096)
        var long = [CChar](repeating: 0, count: 4096)
        while true {
            var a = LIBSSH2_SFTP_ATTRIBUTES()
            let n = libssh2_sftp_readdir_ex(h, &name, name.count, &long, long.count, &a)
            if n == 0 { break }
            if n < 0 { throw error(path) }
            let filename = String(decoding: name.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if filename == "." || filename == ".." { continue }
            let longname = String(cString: long)
            let hasPerms = a.flags & UInt(LIBSSH2_SFTP_ATTR_PERMISSIONS) != 0
            let mode = hasPerms ? UInt(a.permissions) : 0
            let kind: RemoteKind = mode & sIFMT == sIFDIR ? .dir : mode & sIFMT == sIFLNK ? .link : .file
            let hasTime = a.flags & UInt(LIBSSH2_SFTP_ATTR_ACMODTIME) != 0
            out.append(RemoteEntry(
                name: filename, kind: kind,
                size: a.flags & UInt(LIBSSH2_SFTP_ATTR_SIZE) != 0 ? Int64(clamping: a.filesize) : 0,
                mtime: hasTime && a.mtime > 0 ? Date(timeIntervalSince1970: TimeInterval(a.mtime)) : nil,
                perms: hasPerms ? RemoteFiles.modeString(mode) : nil,
                owner: RemoteFiles.owner(fromLongname: longname)))
        }
        // Links: find out whether they point at folders (so a double click opens them).
        for i in out.indices where out[i].kind == .link {
            do {
                let t = try attrs(RemotePath.join(path, out[i].name))
                out[i].linkTo = UInt(t.permissions) & sIFMT == sIFDIR ? .dir : .file
            } catch FilesError.lost {
                throw FilesError.lost
            } catch {
                // broken link
            }
        }
        return out
    }

    func stat(_ path: String) throws -> RemoteKind? {
        do {
            let a = try attrs(path)
            return UInt(a.permissions) & sIFMT == sIFDIR ? .dir : .file
        } catch FilesError.lost {
            throw FilesError.lost
        } catch {
            return nil
        }
    }

    func mkdir(_ path: String) throws {
        if libssh2_sftp_mkdir_ex(try s(), path, UInt32(path.utf8.count), 0o755) != 0 { throw error(path) }
    }

    func rename(_ from: String, _ to: String) throws {
        let flags = Int(LIBSSH2_SFTP_RENAME_OVERWRITE | LIBSSH2_SFTP_RENAME_ATOMIC | LIBSSH2_SFTP_RENAME_NATIVE)
        if libssh2_sftp_rename_ex(try s(), from, UInt32(from.utf8.count), to, UInt32(to.utf8.count), flags) != 0 {
            throw error(from)
        }
    }

    func remove(_ path: String, isDir: Bool) throws {
        let sftp = try s()
        let rc = isDir
            ? libssh2_sftp_rmdir_ex(sftp, path, UInt32(path.utf8.count))
            : libssh2_sftp_unlink_ex(sftp, path, UInt32(path.utf8.count))
        if rc != 0 { throw error(path) }
    }

    func chmod(_ path: String, mode: UInt) throws {
        var a = LIBSSH2_SFTP_ATTRIBUTES()
        a.flags = UInt(LIBSSH2_SFTP_ATTR_PERMISSIONS)
        a.permissions = mode & 0o7777
        if libssh2_sftp_stat_ex(try s(), path, UInt32(path.utf8.count), LIBSSH2_SFTP_SETSTAT, &a) != 0 { throw error(path) }
    }

    func download(_ remote: String, into file: LocalFile, cancel: CancelFlag, onBytes: (Int64) -> Void) throws {
        let sftp = try s()
        guard let h = libssh2_sftp_open_ex(sftp, remote, UInt32(remote.utf8.count), UInt(LIBSSH2_FXF_READ), 0, LIBSSH2_SFTP_OPENFILE) else {
            throw error(remote)
        }
        defer { libssh2_sftp_close_handle(h) }
        // The local file is created only now: a download that can't start leaves nothing behind.
        if let e = file.begin() { throw FilesError.local(e) }
        var buf = [CChar](repeating: 0, count: chunk)
        var done: Int64 = 0
        while true {
            if cancel.isCancelled { throw FilesError.canceled }
            let n = libssh2_sftp_read(h, &buf, buf.count)
            if n == 0 { break }
            if n < 0 { throw cancel.isCancelled ? FilesError.canceled : error(remote) }
            if let e = buf.withUnsafeBytes({ file.put($0.baseAddress!, n) }) { throw FilesError.local(e) }
            done += Int64(n)
            onBytes(done)
        }
    }

    func upload(_ file: LocalFile, to remote: String, cancel: CancelFlag, onBytes: (Int64) -> Void) throws {
        let sftp = try s()
        if let e = file.begin() { throw FilesError.local(e) }
        let flags = UInt(LIBSSH2_FXF_WRITE | LIBSSH2_FXF_CREAT | LIBSSH2_FXF_TRUNC)
        guard let h = libssh2_sftp_open_ex(sftp, remote, UInt32(remote.utf8.count), flags, 0o644, LIBSSH2_SFTP_OPENFILE) else {
            throw error(remote)
        }
        defer { libssh2_sftp_close_handle(h) }
        var buf = [CChar](repeating: 0, count: chunk)
        var done: Int64 = 0
        while true {
            if cancel.isCancelled { throw FilesError.canceled }
            let (n, failed) = buf.withUnsafeMutableBytes { file.take($0.baseAddress!, chunk) }
            if let failed { throw cancel.isCancelled ? FilesError.canceled : FilesError.local(failed) }
            if n == 0 { break }
            var off = 0
            while off < n {
                let w = buf.withUnsafeBufferPointer { libssh2_sftp_write(h, $0.baseAddress! + off, n - off) }
                if w < 0 { throw cancel.isCancelled ? FilesError.canceled : error(remote) }
                off += w
                done += Int64(w)
                onBytes(done)
            }
        }
    }
}

/// SFTP file backend. Browsing uses one connection; each transfer running at the same time gets
/// its own connection (libssh2 sessions are not thread-safe, and cancel can cut one off).
public final class SftpBackend: StreamBackend, @unchecked Sendable {
    public struct Options: Sendable {
        public var host: String
        public var port: Int
        public var user: String
        public var password: String
        /// Folder opened first instead of the home folder.
        public var startDir: String?
        public var timeout: TimeInterval

        public init(host: String, port: Int, user: String, password: String, startDir: String? = nil, timeout: TimeInterval = 15) {
            self.host = host
            self.port = port
            self.user = user
            self.password = password
            self.startDir = startDir
            self.timeout = timeout
        }
    }

    /// Longest wait of one call once connected.
    static let opTimeout: TimeInterval = 30

    let opts: Options
    public let hostKey: HostKey?
    private let browse: SftpLink
    private let lock = NSLock()
    private let poolLock = NSLock()
    private var idle: [SftpLink] = []
    private var busy: [ObjectIdentifier: SftpLink] = [:]
    private var closed = false
    private var lostReported = false
    private var keepalive: DispatchSourceTimer?
    private let freed = DispatchGroup()
    private let lostLock = NSLock()
    private var lostHandler: (@Sendable (String?) -> Void)?

    public var onLost: (@Sendable (String?) -> Void)? {
        get { lostLock.lock(); defer { lostLock.unlock() }; return lostHandler }
        set { lostLock.lock(); lostHandler = newValue; lostLock.unlock() }
    }

    private init(opts: Options, browse: SftpLink) {
        self.opts = opts
        self.browse = browse
        hostKey = browse.conn.hostKey
        startKeepalive()
    }

    /// Connect: TCP + handshake, then `trust` decides on the host key, then login and SFTP.
    public static func connect(_ opts: Options, trust: @Sendable (HostKey?) async -> Bool) async throws -> SftpBackend {
        let conn = SshConnection(label: "sftp")
        let key: HostKey? = try await run(conn.queue) {
            try conn.connect(host: opts.host, port: opts.port, timeout: opts.timeout, password: opts.password)
            return conn.hostKey
        }
        guard await trust(key) else {
            try? await run(conn.queue) { conn.closeNow() }
            throw SshError.hostKeyRejected
        }
        let link = SftpLink(conn: conn)
        do {
            try await run(conn.queue) {
                try conn.authenticate(user: opts.user, password: opts.password)
                try link.start(timeout: SftpBackend.opTimeout)
            }
        } catch {
            try? await run(conn.queue) { link.close() }
            throw error
        }
        return SftpBackend(opts: opts, browse: link)
    }

    static func run<T: Sendable>(_ q: DispatchQueue, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            q.async {
                do { cont.resume(returning: try work()) } catch { cont.resume(throwing: error) }
            }
        }
    }

    // MARK: browsing (serialized on the browse connection)

    private func onBrowse<T>(_ f: (SftpLink) throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        if closed { throw FilesError.lost }
        do {
            return try f(browse)
        } catch FilesError.lost {
            reportLost()
            throw FilesError.lost
        }
    }

    public func home() throws -> String {
        try onBrowse { l in
            if let d = opts.startDir, !d.isEmpty { return try l.realpath(d) }
            return try l.realpath(".")
        }
    }

    public func list(_ path: String) throws -> [RemoteEntry] { try onBrowse { try $0.list(path) } }
    public func stat(_ path: String) throws -> RemoteKind? { try onBrowse { try $0.stat(path) } }
    public func mkdir(_ path: String) throws { try onBrowse { try $0.mkdir(path) } }
    public func rename(_ from: String, to: String) throws { try onBrowse { try $0.rename(from, to) } }
    public func remove(_ path: String, isDir: Bool) throws { try onBrowse { try $0.remove(path, isDir: isDir) } }
    public func chmod(_ path: String, mode: UInt) throws { try onBrowse { try $0.chmod(path, mode: mode) } }

    // MARK: transfers (own connection each)

    private func takeLink() throws -> SftpLink {
        poolLock.lock()
        if closed {
            poolLock.unlock()
            throw FilesError.lost
        }
        if let l = idle.popLast() {
            busy[ObjectIdentifier(l)] = l
            poolLock.unlock()
            return l
        }
        poolLock.unlock()
        let conn = SshConnection(label: "sftp-transfer")
        let link = SftpLink(conn: conn)
        do {
            try conn.connect(host: opts.host, port: opts.port, timeout: opts.timeout, password: opts.password)
            // Same server as the one the user accepted.
            if let k = hostKey, conn.hostKey != k { throw SshError.hostKeyRejected }
            try conn.authenticate(user: opts.user, password: opts.password)
            try link.start(timeout: Self.opTimeout)
        } catch {
            link.close()
            throw error
        }
        poolLock.lock()
        busy[ObjectIdentifier(link)] = link
        let isClosed = closed
        poolLock.unlock()
        if isClosed {
            giveBack(link, healthy: false)
            throw FilesError.lost
        }
        return link
    }

    private func giveBack(_ link: SftpLink, healthy: Bool) {
        poolLock.lock()
        busy[ObjectIdentifier(link)] = nil
        let keep = healthy && !closed
        if keep { idle.append(link) }
        poolLock.unlock()
        if !keep { link.close() }
    }

    private func transfer(_ cancel: CancelFlag, _ f: (SftpLink) throws -> Void) throws {
        if cancel.isCancelled { throw FilesError.canceled }
        let link = try takeLink()
        cancel.onCancel { link.conn.abort() }
        do {
            try f(link)
            giveBack(link, healthy: !cancel.isCancelled)
        } catch {
            giveBack(link, healthy: false)
            throw cancel.isCancelled ? FilesError.canceled : error
        }
    }

    public func download(_ remote: String, to local: URL, cancel: CancelFlag, onBytes: @escaping @Sendable (Int64) -> Void) throws {
        try download(remote, into: LocalFile.writing(local), cancel: cancel, onBytes: onBytes)
    }

    public func upload(_ local: URL, to remote: String, cancel: CancelFlag, onBytes: @escaping @Sendable (Int64) -> Void) throws {
        try upload(LocalFile.reading(local), size: FilesEngine.localSize(local), to: remote, cancel: cancel, onBytes: onBytes)
    }

    public func download(_ remote: String, into file: LocalFile, cancel: CancelFlag, onBytes: @escaping @Sendable (Int64) -> Void) throws {
        var ok = false
        defer { file.finish(ok: ok) }
        try transfer(cancel) { try $0.download(remote, into: file, cancel: cancel, onBytes: onBytes) }
        ok = true
    }

    public func upload(_ file: LocalFile, size: Int64, to remote: String, cancel: CancelFlag, onBytes: @escaping @Sendable (Int64) -> Void) throws {
        defer { file.finish(ok: true) }
        try transfer(cancel) { try $0.upload(file, to: remote, cancel: cancel, onBytes: onBytes) }
    }

    // MARK: life

    private func startKeepalive() {
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        t.schedule(deadline: .now() + 20, repeating: 20)
        t.setEventHandler { [weak self] in self?.ping() }
        keepalive = t
        t.resume()
    }

    /// Servers and NATs drop idle connections; a failed keepalive means the tab has lost it.
    private func ping() {
        guard lock.try() else { return } // busy browsing — alive anyway
        defer { lock.unlock() }
        guard !closed, let session = browse.conn.session else { return }
        var next: Int32 = 0
        if libssh2_keepalive_send(session, &next) != 0 { reportLost() }
    }

    private func reportLost() {
        lostLock.lock()
        let first = !lostReported && !closed
        lostReported = true
        let h = lostHandler
        lostLock.unlock()
        if first { h?(nil) }
    }

    public func close() {
        keepalive?.cancel()
        keepalive = nil
        poolLock.lock()
        closed = true
        let spare = idle
        let running = Array(busy.values)
        idle.removeAll()
        poolLock.unlock()
        lostLock.lock()
        lostReported = true
        lostLock.unlock()
        // Cut every socket first: whatever waits on the network returns, and nothing below
        // talks to a server that may be gone (a VPN that went down while the Mac slept).
        // Running transfers close their own link on the way out.
        browse.conn.abort()
        for l in running { l.conn.abort() }
        for l in spare { l.conn.abort() }
        // Freeing the sessions is done away from the caller — the window's thread closes a tab
        // with this — and may wait a second at most: the window never waits for the network.
        let browse = self.browse
        let lock = self.lock
        let freed = self.freed
        freed.enter()
        DispatchQueue.global(qos: .utility).async {
            lock.lock()
            browse.conn.setTimeout(1)
            browse.close()
            lock.unlock()
            for l in spare {
                l.conn.setTimeout(1)
                l.close()
            }
            freed.leave()
        }
    }

    /// Wait until close() has freed the sessions in the background (false: not within the
    /// time). A process must not end under that work: the libraries' clean-up at exit would
    /// run while a session is still being freed.
    @discardableResult
    func waitFreed(timeout: TimeInterval) -> Bool {
        freed.wait(timeout: .now() + timeout) == .success
    }

    deinit { keepalive?.cancel() }
}
