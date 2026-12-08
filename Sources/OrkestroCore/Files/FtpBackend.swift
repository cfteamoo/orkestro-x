import CLibCurl
import Crypto
import Foundation

#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// FTP connection failures, with texts for the tab.
public enum FtpError: Error, Equatable {
    /// The server never answered (timeout, no route) — worth one more try after a fresh VPN.
    case noAnswer
    case refused
    case resolve
    case authFailed
    case tls(String)
    case certRejected
    case other(String)

    public var message: String {
        switch self {
        case .noAnswer: return L.t("errors.timeout")
        case .refused: return L.t("errors.refused")
        case .resolve: return L.t("errors.dns")
        case .authFailed: return L.t("errors.auth")
        case .tls: return L.t("errors.tls")
        case .certRejected: return L.t("trust.declined")
        case .other(let s): return s
        }
    }

    public var noAnswer: Bool { self == .noAnswer }
}

/// A server certificate as the trust check needs it.
public struct TlsCertificate: Sendable, Equatable {
    /// DER of every certificate the server sent, the server's own first.
    public var chain: [Data]
    /// SHA-256 of the server's certificate, "AB:CD:…" (the same as Orkestro stores).
    public var fingerprint: String
    public var subject: String?
    public var issuer: String?

    public init(chain: [Data], subject: String? = nil, issuer: String? = nil) {
        self.chain = chain
        fingerprint = chain.first.map(Self.fingerprint) ?? ""
        self.subject = subject
        self.issuer = issuer
    }

    public static func fingerprint(_ der: Data) -> String {
        SHA256.hash(data: der).map { String(format: "%02X", $0) }.joined(separator: ":")
    }
}

// CURL_GLOBAL_SSL | CURL_GLOBAL_WIN32 (CURL_GLOBAL_DEFAULT is a macro Swift may not import).
private let curlInit: Void = { _ = curl_global_init(3) }()

/// One libcurl handle. Keeps its connection between calls (curl reuses it, and reconnects when
/// the server dropped an idle one). Not thread-safe.
final class CurlConn: @unchecked Sendable {
    let h: UnsafeMutableRawPointer
    private let errbuf = UnsafeMutablePointer<CChar>.allocate(capacity: Int(CURL_ERROR_SIZE) + 1)
    /// The accepted key could not be pinned on this handle: nothing may be sent through it.
    private var pinFailed = false

    init() {
        _ = curlInit
        h = curl_easy_init()
        errbuf[0] = 0
    }

    deinit {
        curl_easy_cleanup(h)
        errbuf.deallocate()
    }

    /// Fresh options for one call; the connection itself stays.
    func reset(_ o: FtpBackend.Options, url: String) {
        curl_easy_reset(h)
        set(CURLOPT_URL, url)
        set(CURLOPT_USERNAME, o.user.isEmpty ? "anonymous" : o.user)
        set(CURLOPT_PASSWORD, o.user.isEmpty && o.password.isEmpty ? "guest" : o.password)
        set(CURLOPT_CONNECTTIMEOUT_MS, Int(o.timeout * 1000))
        set(CURLOPT_SERVER_RESPONSE_TIMEOUT, 30)
        // A stalled transfer (nothing for 30 s) ends instead of hanging.
        set(CURLOPT_LOW_SPEED_LIMIT, 1)
        set(CURLOPT_LOW_SPEED_TIME, 30)
        set(CURLOPT_FTP_FILEMETHOD, orx_ftp_singlecwd())
        // Servers behind NAT often announce a private address for passive mode: use the control one.
        set(CURLOPT_FTP_SKIP_PASV_IP, 1)
        set(CURLOPT_NOSIGNAL, 1)
        set(CURLOPT_TCP_KEEPALIVE, 1)
        if o.encryption != .none {
            if o.encryption == .explicit { set(CURLOPT_USE_SSL, orx_usessl_all()) }
            // Self-signed certificates are common on FTP servers: the trust check (when on) decides.
            set(CURLOPT_SSL_VERIFYPEER, 0)
            set(CURLOPT_SSL_VERIFYHOST, 0)
            set(CURLOPT_CERTINFO, 1)
        }
        // The certificate the user accepted: curl compares the server's public key with it in the
        // TLS handshake of every connection made with this handle (control and data), so the
        // username and password go only to the server that was shown.
        pinFailed = false
        if let pin = o.pinnedKey {
            pinFailed = o.encryption == .none || orx_set_str(h, CURLOPT_PINNEDPUBLICKEY, "sha256//" + pin) != CURLE_OK
        }
        errbuf[0] = 0
        _ = orx_set_ptr(h, CURLOPT_ERRORBUFFER, errbuf)
    }

    func set(_ o: CURLoption, _ v: Int) { _ = orx_set_long(h, o, v) }
    func set(_ o: CURLoption, _ v: String) { _ = orx_set_str(h, o, v) }

    func perform() -> CURLcode { pinFailed ? CURLE_SSL_PINNEDPUBKEYNOTMATCH : curl_easy_perform(h) }

    var errorText: String {
        String(cString: errbuf)
    }

    var responseCode: Int {
        var v = 0
        _ = orx_get_long(h, CURLINFO_RESPONSE_CODE, &v)
        return v
    }

    var osErrno: Int32 {
        var v = 0
        _ = orx_get_long(h, CURLINFO_OS_ERRNO, &v)
        return Int32(v)
    }

    var entryPath: String? {
        var p: UnsafeMutablePointer<CChar>?
        guard orx_get_str(h, CURLINFO_FTP_ENTRY_PATH, &p) == CURLE_OK, let p else { return nil }
        return String(cString: p)
    }

    /// The certificate chain of the last TLS connection (only when it was a new connection).
    var certificate: TlsCertificate? {
        var ci: UnsafeMutablePointer<curl_certinfo>?
        guard orx_get_certinfo(h, &ci) == CURLE_OK, let ci, ci.pointee.num_of_certs > 0, let lists = ci.pointee.certinfo else { return nil }
        var chain: [Data] = []
        var subject: String?
        var issuer: String?
        for i in 0..<Int(ci.pointee.num_of_certs) {
            var item = lists[i]
            while let it = item {
                let s = String(cString: it.pointee.data)
                if s.hasPrefix("Cert:") {
                    if let der = Self.der(fromPem: String(s.dropFirst(5))) { chain.append(der) }
                } else if i == 0 && s.hasPrefix("Subject:") {
                    subject = Self.commonName(String(s.dropFirst(8)))
                } else if i == 0 && s.hasPrefix("Issuer:") {
                    issuer = Self.commonName(String(s.dropFirst(7)))
                }
                item = it.pointee.next
            }
        }
        return chain.isEmpty ? nil : TlsCertificate(chain: chain, subject: subject, issuer: issuer)
    }

    static func der(fromPem pem: String) -> Data? {
        let body = pem.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
        return Data(base64Encoded: body.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// "C = US, O = Example, CN = ftp.example.com" (or "/CN=…") → "ftp.example.com".
    static func commonName(_ dn: String) -> String {
        for part in dn.split(whereSeparator: { $0 == "," || $0 == "/" }) {
            let p = part.trimmingCharacters(in: .whitespaces)
            if p.hasPrefix("CN") , let eq = p.firstIndex(of: "=") {
                return p[p.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            }
        }
        return dn.trimmingCharacters(in: .whitespaces)
    }
}

/// Context for curl's C callbacks (read/write a file, progress, cancel).
private final class IOBox {
    /// The local side of a transfer; nil: the answer is collected in `text` (listings).
    let file: LocalFile?
    let cancel: CancelFlag?
    let onBytes: ((Int64) -> Void)?
    let upload: Bool
    var text = Data()
    var localError: String?
    /// Any bytes went through (then a retry would not be safe to hide).
    var moved = false
    init(file: LocalFile? = nil, cancel: CancelFlag? = nil, upload: Bool = false, onBytes: ((Int64) -> Void)? = nil) {
        self.file = file
        self.cancel = cancel
        self.upload = upload
        self.onBytes = onBytes
    }
}

private let writeToBox: orx_io_cb = { data, size, count, user in
    guard let data, let user else { return 0 }
    let box = Unmanaged<IOBox>.fromOpaque(user).takeUnretainedValue()
    let n = size * count
    guard let file = box.file else {
        box.text.append(UnsafeRawPointer(data).assumingMemoryBound(to: UInt8.self), count: n)
        return n
    }
    if let e = file.put(UnsafeRawPointer(data), n) {
        box.localError = e
        return 0
    }
    return n
}

private let readFromBox: orx_io_cb = { data, size, count, user in
    guard let data, let user else { return 0 }
    let box = Unmanaged<IOBox>.fromOpaque(user).takeUnretainedValue()
    guard let file = box.file else { return 0 }
    let (n, failed) = file.take(UnsafeMutableRawPointer(data), size * count)
    if let failed {
        box.localError = failed
        return Int(CURL_READFUNC_ABORT)
    }
    return n
}

private let progressOfBox: orx_xfer_cb = { user, _, dlnow, _, ulnow in
    guard let user else { return 0 }
    let box = Unmanaged<IOBox>.fromOpaque(user).takeUnretainedValue()
    if box.cancel?.isCancelled == true { return 1 }
    let n = Int64(box.upload ? ulnow : dlnow)
    if n > 0 { box.moved = true }
    box.onBytes?(n)
    return 0
}

/// FTP and FTPS (explicit or implicit TLS) on libcurl. Browsing uses one handle; each transfer
/// running at the same time gets its own (and so its own connection).
public final class FtpBackend: StreamBackend, @unchecked Sendable {
    public enum Encryption: String, Sendable { case none, explicit, implicit }

    public struct Options: Sendable {
        public var host: String
        public var port: Int
        public var user: String
        public var password: String
        public var startDir: String?
        public var encryption: Encryption
        public var timeout: TimeInterval
        /// base64 SHA-256 of the public key every connection must present (set by connect() once
        /// the certificate is accepted; nil = the certificate check is off).
        var pinnedKey: String?

        public init(host: String, port: Int, user: String, password: String, startDir: String? = nil,
                    encryption: Encryption, timeout: TimeInterval = 15) {
            self.host = host
            self.port = port
            self.user = user
            self.password = password
            self.startDir = startDir
            self.encryption = encryption
            self.timeout = timeout
        }
    }

    enum ListMode { case mlsd, listAll, list }

    let opts: Options
    public let certificate: TlsCertificate?
    private let entry: String
    private let browse: CurlConn
    private let lock = NSLock()
    private let poolLock = NSLock()
    private var idle: [CurlConn] = []
    private var closed = false
    private var listMode: ListMode = .mlsd

    /// FTP reconnects on the next operation: the tab never loses it.
    public var onLost: (@Sendable (String?) -> Void)?

    private init(opts: Options, browse: CurlConn, entry: String, certificate: TlsCertificate?) {
        self.opts = opts
        self.browse = browse
        self.entry = entry
        self.certificate = certificate
    }

    /// Connect and log in. With `trust` (the certificate check is on, FTPS only) the certificate
    /// is first fetched on a separate connection without the password and shown to `trust`.
    /// Its public key is then pinned: the login connection and every later one (transfers,
    /// reconnects) must present that key in the TLS handshake, before anything is sent.
    public static func connect(_ options: Options, trust: (@Sendable (TlsCertificate) async -> Bool)?) async throws -> FtpBackend {
        var accepted: TlsCertificate?
        var pinned = options
        if let trust, options.encryption != .none {
            let cert = try await run { try FtpBackend.probeCertificate(options) }
            guard await trust(cert) else { throw FtpError.certRejected }
            // A certificate whose key can't be read can't be held to: no connection then.
            guard let der = cert.chain.first, let info = X509Info(der: der) else { throw FtpError.tls("") }
            pinned.pinnedKey = info.publicKeyPin
            accepted = cert
        }
        let opts = pinned
        let found = accepted
        let (conn, entry, cert): (CurlConn, String, TlsCertificate?) = try await run {
            let c = CurlConn()
            c.reset(opts, url: FtpBackend.rootURL(opts))
            c.set(CURLOPT_NOBODY, 1)
            let rc = c.perform()
            if rc != CURLE_OK { throw FtpBackend.mapConnect(rc, c) }
            let cert = c.certificate
            if let found, let cert, cert.fingerprint != found.fingerprint { throw FtpError.certRejected }
            return (c, c.entryPath ?? "/", cert)
        }
        return FtpBackend(opts: opts, browse: conn, entry: entry, certificate: cert ?? found)
    }

    /// The server's certificate from a TLS handshake alone, on a throwaway connection: a key no
    /// server has is "pinned", so curl ends the connection as soon as the certificate has arrived
    /// — before any FTP login. (The probe used to log in as "anonymous": a failed login in the
    /// server's log at every connection, which a server guarding against password guessing may
    /// answer by blocking the address.)
    static func probeCertificate(_ opts: Options) throws -> TlsCertificate {
        let c = CurlConn()
        var probe = opts
        // Never sent when the handshake stops as meant; not ours in any case.
        probe.user = "anonymous"
        probe.password = "guest"
        probe.pinnedKey = Data(repeating: 0, count: 32).base64EncodedString()
        c.reset(probe, url: rootURL(probe))
        c.set(CURLOPT_NOBODY, 1)
        let rc = c.perform()
        if let cert = c.certificate { return cert }
        if rc != CURLE_SSL_PINNEDPUBKEYNOTMATCH { throw rc == CURLE_OK ? FtpError.tls("") : mapConnect(rc, c) }
        // This TLS library keeps no certificate of a handshake it refused: the older way.
        return try probeWithLogin(opts)
    }

    /// TLS handshake without our password: anonymous login on a throwaway connection, whatever
    /// its outcome; only the certificate is kept.
    static func probeWithLogin(_ opts: Options) throws -> TlsCertificate {
        let c = CurlConn()
        var probe = opts
        probe.user = "anonymous"
        probe.password = "guest"
        probe.pinnedKey = nil
        c.reset(probe, url: rootURL(probe))
        c.set(CURLOPT_NOBODY, 1)
        let rc = c.perform()
        if let cert = c.certificate { return cert }
        throw rc == CURLE_OK ? FtpError.tls("") : mapConnect(rc, c)
    }

    static func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                do { cont.resume(returning: try work()) } catch { cont.resume(throwing: error) }
            }
        }
    }

    // MARK: URLs

    static func rootURL(_ o: Options) -> String {
        let scheme = o.encryption == .implicit ? "ftps" : "ftp"
        let host = o.host.contains(":") && !o.host.hasPrefix("[") ? "[\(o.host)]" : o.host
        return "\(scheme)://\(host):\(o.port)/"
    }

    /// Absolute remote path → URL ("%2F" makes curl treat it as absolute, not login-relative).
    static func url(_ o: Options, _ path: String, dir: Bool) -> String {
        let parts = path.split(separator: "/").map { escape(String($0)) }
        var u = rootURL(o) + "%2F" + parts.joined(separator: "/")
        if dir && !parts.isEmpty { u += "/" }
        return u
    }

    static func escape(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~!$&'()*+,=:@")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    // MARK: errors

    static func mapConnect(_ rc: CURLcode, _ c: CurlConn) -> Error {
        switch rc {
        case CURLE_COULDNT_RESOLVE_HOST: return FtpError.resolve
        case CURLE_COULDNT_CONNECT:
            return c.osErrno == ECONNREFUSED ? FtpError.refused : FtpError.noAnswer
        case CURLE_OPERATION_TIMEDOUT, CURLE_FTP_ACCEPT_TIMEOUT: return FtpError.noAnswer
        case CURLE_LOGIN_DENIED: return FtpError.authFailed
        case CURLE_SSL_PINNEDPUBKEYNOTMATCH: return FtpError.certRejected
        case CURLE_USE_SSL_FAILED, CURLE_SSL_CONNECT_ERROR, CURLE_SSL_CERTPROBLEM, CURLE_SSL_CIPHER,
             CURLE_PEER_FAILED_VERIFICATION, CURLE_SSL_ENGINE_NOTFOUND:
            return FtpError.tls(c.errorText)
        case CURLE_WEIRD_SERVER_REPLY:
            return FtpError.other("FTP: " + c.errorText)
        default:
            return mapOp(rc, c, path: "/")
        }
    }

    static func mapOp(_ rc: CURLcode, _ c: CurlConn, path: String) -> Error {
        switch rc {
        // Another server answered (not the key that was accepted): nothing was sent to it.
        case CURLE_SSL_PINNEDPUBKEYNOTMATCH: return FtpError.certRejected
        case CURLE_ABORTED_BY_CALLBACK: return FilesError.canceled
        case CURLE_REMOTE_FILE_NOT_FOUND: return FilesError.notFound(path)
        case CURLE_REMOTE_ACCESS_DENIED: return c.responseCode == 550 ? FilesError.notFound(path) : FilesError.denied(path)
        case CURLE_REMOTE_DISK_FULL: return FilesError.noSpace
        case CURLE_QUOTE_ERROR, CURLE_UPLOAD_FAILED, CURLE_FTP_COULDNT_RETR_FILE:
            return FilesError.refused(path)
        case CURLE_WRITE_ERROR, CURLE_READ_ERROR: return FilesError.local(c.errorText)
        case CURLE_COULDNT_CONNECT, CURLE_COULDNT_RESOLVE_HOST, CURLE_OPERATION_TIMEDOUT:
            return FilesError.lost
        case CURLE_RECV_ERROR, CURLE_SEND_ERROR, CURLE_GOT_NOTHING, CURLE_PARTIAL_FILE, CURLE_FTP_ACCEPT_FAILED,
             CURLE_FTP_CANT_GET_HOST, CURLE_SSL_CONNECT_ERROR:
            let t = c.errorText
            return FilesError.server(L.t("files.err.broke", t.isEmpty ? String(cString: curl_easy_strerror(rc)) : t))
        case CURLE_LOGIN_DENIED: return FtpError.authFailed
        default:
            let t = c.errorText
            return FilesError.server(t.isEmpty ? String(cString: curl_easy_strerror(rc)) : t)
        }
    }

    // MARK: browsing

    private func onBrowse<T>(_ f: (CurlConn) throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        if closed { throw FilesError.lost }
        return try f(browse)
    }

    public func home() throws -> String {
        guard let d = opts.startDir?.trimmingCharacters(in: .whitespaces), !d.isEmpty else { return entry }
        let path = d.hasPrefix("/") ? d : RemotePath.join(entry, d)
        return try stat(path) == .dir ? RemotePath.trimSlashes(path) : entry
    }

    /// Run a listing command on a folder and return its text.
    private func fetchListing(_ c: CurlConn, _ path: String, command: String) throws -> String {
        c.reset(opts, url: Self.url(opts, path, dir: true))
        c.set(CURLOPT_CUSTOMREQUEST, command)
        let box = IOBox()
        let ref = Unmanaged.passRetained(box)
        defer { ref.release() }
        _ = orx_set_io(c.h, CURLOPT_WRITEFUNCTION, writeToBox)
        _ = orx_set_ptr(c.h, CURLOPT_WRITEDATA, ref.toOpaque())
        let rc = c.perform()
        if rc != CURLE_OK { throw Self.mapOp(rc, c, path: path) }
        return String(decoding: box.text, as: UTF8.self)
    }

    public func list(_ path: String) throws -> [RemoteEntry] {
        try onBrowse { c in
            // MLSD where the server has it (exact sizes and times), otherwise LIST -a, then LIST.
            while true {
                let mode = listMode
                do {
                    switch mode {
                    case .mlsd:
                        let text = try fetchListing(c, path, command: "MLSD")
                        return text.split(whereSeparator: \.isNewline).compactMap { FtpListing.parseMlsd(String($0)) }
                    case .listAll, .list:
                        let text = try fetchListing(c, path, command: mode == .listAll ? "LIST -a" : "LIST")
                        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
                        let entries = lines.compactMap { FtpListing.parseList($0) }
                        // Some servers take "-a" for a file name and list nothing.
                        if mode == .listAll && entries.isEmpty && lines.isEmpty { listMode = .list; continue }
                        return entries
                    }
                } catch let e as FilesError {
                    // Not found / no access / lost are about the folder, not the command.
                    if case .refused = e, mode != .list {
                        listMode = mode == .mlsd ? .listAll : .list
                        continue
                    }
                    if case .server = e, mode != .list {
                        listMode = mode == .mlsd ? .listAll : .list
                        continue
                    }
                    throw e
                }
            }
        }
    }

    public func stat(_ path: String) throws -> RemoteKind? {
        try onBrowse { c in
            c.reset(opts, url: Self.url(opts, path, dir: true))
            c.set(CURLOPT_NOBODY, 1)
            if c.perform() == CURLE_OK { return .dir }
            c.reset(opts, url: Self.url(opts, path, dir: false))
            c.set(CURLOPT_NOBODY, 1)
            let rc = c.perform()
            if rc == CURLE_OK { return .file }
            if case FilesError.lost = Self.mapOp(rc, c, path: path) { throw FilesError.lost }
            return nil
        }
    }

    /// FTP commands on the control connection (after login, before anything else).
    private func quote(_ commands: [String], path: String) throws {
        // A line break in a name would end the command and start another one of the name's making.
        if commands.contains(where: RemotePath.hasControlCharacters) { throw FilesError.server(L.t("files.err.badName")) }
        try onBrowse { c in
            c.reset(opts, url: Self.rootURL(opts))
            c.set(CURLOPT_NOBODY, 1)
            var list: UnsafeMutablePointer<curl_slist>?
            for cmd in commands { list = curl_slist_append(list, cmd) }
            defer { curl_slist_free_all(list) }
            _ = orx_set_slist(c.h, CURLOPT_QUOTE, list)
            let rc = c.perform()
            _ = orx_set_slist(c.h, CURLOPT_QUOTE, nil)
            if rc != CURLE_OK {
                if rc == CURLE_QUOTE_ERROR {
                    switch c.responseCode {
                    case 550: throw FilesError.refused(path)
                    case 553: throw FilesError.denied(path)
                    case 552: throw FilesError.noSpace
                    default: throw FilesError.refused(path)
                    }
                }
                throw Self.mapOp(rc, c, path: path)
            }
        }
    }

    public func mkdir(_ path: String) throws { try quote(["MKD \(path)"], path: path) }
    public func rename(_ from: String, to: String) throws { try quote(["RNFR \(from)", "RNTO \(to)"], path: from) }
    public func remove(_ path: String, isDir: Bool) throws { try quote([isDir ? "RMD \(path)" : "DELE \(path)"], path: path) }
    public func chmod(_ path: String, mode: UInt) throws { try quote(["SITE CHMOD \(String(mode & 0o7777, radix: 8)) \(path)"], path: path) }

    // MARK: transfers

    private func takeConn() throws -> CurlConn {
        poolLock.lock()
        defer { poolLock.unlock() }
        if closed { throw FilesError.lost }
        return idle.popLast() ?? CurlConn()
    }

    private func giveBack(_ c: CurlConn, healthy: Bool) {
        poolLock.lock()
        if !closed && healthy { idle.append(c) }
        poolLock.unlock()
    }

    /// Errors where the connection itself broke (not the file): worth one more try on a fresh one.
    static func connectionBroke(_ rc: CURLcode) -> Bool {
        [CURLE_RECV_ERROR, CURLE_SEND_ERROR, CURLE_GOT_NOTHING, CURLE_COULDNT_CONNECT, CURLE_OPERATION_TIMEDOUT,
         CURLE_FTP_ACCEPT_FAILED, CURLE_FTP_ACCEPT_TIMEOUT, CURLE_SSL_CONNECT_ERROR, CURLE_FTP_CANT_GET_HOST,
         CURLE_WEIRD_SERVER_REPLY].contains(rc)
    }

    /// The server refused the data connection before any data: with TLS, vsftpd and others want it
    /// to resume the control connection's session ("522 … session reuse required"). After an
    /// upload, the session curl keeps for that can be out of date (the new one the server issued
    /// was never read), and the next transfer on the same connection is refused: measured with
    /// libcurl 8.5, a download after a small upload about 1 time in 4, a second upload nearly
    /// always. A fresh connection has a fresh session, so one more try there is safe: the server
    /// took or gave nothing.
    static func dataRefused(_ rc: CURLcode, _ c: CurlConn, moved: Bool) -> Bool {
        c.responseCode == 522 || (rc == CURLE_PARTIAL_FILE && !moved)
    }

    private func transfer(_ url: String, path: String, file: LocalFile, upload: Bool, size: Int64, cancel: CancelFlag,
                          onBytes: @escaping @Sendable (Int64) -> Void) throws {
        var attempt = 0
        while true {
            attempt += 1
            if cancel.isCancelled { throw FilesError.canceled }
            if attempt > 1 { file.startOver() }
            let c = try takeConn()
            let (rc, moved) = once(c, url: url, file: file, upload: upload, size: size, cancel: cancel, onBytes: onBytes)
            if cancel.isCancelled {
                giveBack(c, healthy: false)
                throw FilesError.canceled
            }
            if case .failure(let e) = rc {
                giveBack(c, healthy: false)
                throw e
            }
            guard case .success(let code) = rc else { continue }
            if code == CURLE_OK {
                giveBack(c, healthy: true)
                return
            }
            giveBack(c, healthy: false)
            if attempt == 1 && !moved && Self.connectionBroke(code) { continue }
            // The handle is not given back, so the next try is on a new connection.
            if attempt == 1 && Self.dataRefused(code, c, moved: moved) { continue }
            throw Self.mapOp(code, c, path: path)
        }
    }

    /// One try: the curl result (or a local file error) and whether any bytes moved.
    private func once(_ c: CurlConn, url: String, file: LocalFile, upload: Bool, size: Int64, cancel: CancelFlag,
                      onBytes: @escaping @Sendable (Int64) -> Void) -> (Result<CURLcode, Error>, Bool) {
        c.reset(opts, url: url)
        let box = IOBox(file: file, cancel: cancel, upload: upload, onBytes: onBytes)
        let ref = Unmanaged.passRetained(box)
        defer { ref.release() }
        let ctx = ref.toOpaque()
        if upload {
            c.set(CURLOPT_UPLOAD, 1)
            _ = orx_set_off(c.h, CURLOPT_INFILESIZE_LARGE, curl_off_t(size))
            _ = orx_set_io(c.h, CURLOPT_READFUNCTION, readFromBox)
            _ = orx_set_ptr(c.h, CURLOPT_READDATA, ctx)
        } else {
            _ = orx_set_io(c.h, CURLOPT_WRITEFUNCTION, writeToBox)
            _ = orx_set_ptr(c.h, CURLOPT_WRITEDATA, ctx)
        }
        c.set(CURLOPT_NOPROGRESS, 0)
        _ = orx_set_xfer(c.h, progressOfBox)
        _ = orx_set_ptr(c.h, CURLOPT_XFERINFODATA, ctx)
        let rc = c.perform()
        if let e = box.localError { return (.failure(FilesError.local(e)), box.moved) }
        return (.success(rc), box.moved)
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
        if let e = file.begin() { throw FilesError.local(e) }
        try transfer(Self.url(opts, remote, dir: false), path: remote, file: file, upload: false, size: -1, cancel: cancel, onBytes: onBytes)
        ok = true
    }

    public func upload(_ file: LocalFile, size: Int64, to remote: String, cancel: CancelFlag, onBytes: @escaping @Sendable (Int64) -> Void) throws {
        defer { file.finish(ok: true) }
        if let e = file.begin() { throw FilesError.local(e) }
        try transfer(Self.url(opts, remote, dir: false), path: remote, file: file, upload: true, size: size, cancel: cancel, onBytes: onBytes)
    }

    public func close() {
        poolLock.lock()
        closed = true
        idle.removeAll()
        poolLock.unlock()
    }
}
