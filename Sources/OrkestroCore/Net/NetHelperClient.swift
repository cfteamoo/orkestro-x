import Foundation

#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

private func closeDescriptor(_ fd: Int32) { _ = close(fd) }

private func lastErrorText() -> String { String(cString: strerror(errno)) }

/// One network helper process: starts it, reads its messages, writes to it.
public final class NetHelperProcess: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let errors = Pipe()
    private let writeQueue = DispatchQueue(label: "orkestro.net-helper.write")
    private let lock = NSLock()
    private var stopped = false
    private var endReported = false
    private var errText = ""
    private var logLines: [String] = []

    /// Every message, in order, on the helper's reading thread. Set before start().
    public var onMessage: ((UInt8, Data) -> Void)?
    /// The helper ended; comes after its last message. Set before start().
    public var onEnd: (() -> Void)?

    public init() {}

    deinit { stop() }

    /// The last lines the helper wrote to stderr.
    public var log: [String] {
        lock.lock()
        defer { lock.unlock() }
        return logLines
    }

    public func start(_ executable: URL) throws {
        process.executableURL = executable
        // The same few variables as the RDP helper gets; nothing else of the app's environment.
        process.environment = ProcessInfo.processInfo.environment.filter { RdpHelperProcess.inherited.contains($0.key) }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        process.terminationHandler = { [weak self] _ in
            // Should the output never close, the end is reported anyway.
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [weak self] in self?.reportEnd() }
        }
        ProcessSignals.ignoreBrokenPipe()
        try process.run()
        PipeReading.start(errors, size: 16 * 1024, onData: { [weak self] d in
            self?.addLog(String(decoding: d, as: UTF8.self))
        })
        let fd = output.fileHandleForReading.fileDescriptor
        // The pipe object is kept by the thread, so the descriptor stays open while it reads.
        let pipe = output
        Thread.detachNewThread { [weak self] in
            var reader = RdpFrameReader()
            var buf = [UInt8](repeating: 0, count: 256 * 1024)
            while true {
                let n = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { break }
                reader.push(Data(buf[0..<n]))
                while let m = reader.next() {
                    guard let me = self else { break }
                    me.onMessage?(m.type, m.payload)
                }
            }
            _ = pipe
            self?.reportEnd()
        }
    }

    private func reportEnd() {
        lock.lock()
        let first = !endReported
        endReported = true
        lock.unlock()
        if first { onEnd?() }
    }

    private func addLog(_ text: String) {
        lock.lock()
        errText += text
        var parts = errText.components(separatedBy: "\n")
        errText = parts.removeLast()
        for p in parts {
            let t = p.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty { logLines.append(t) }
        }
        if logLines.count > 30 { logLines.removeFirst(logLines.count - 30) }
        lock.unlock()
    }

    /// Send a message; never blocks the caller. Messages go out in the order they were sent.
    public func send(_ data: Data) {
        let handle = input.fileHandleForWriting
        writeQueue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let gone = self.stopped
            self.lock.unlock()
            if gone { return }
            do {
                try handle.write(contentsOf: data)
            } catch {
                // The helper is gone; its end is reported separately.
            }
        }
    }

    /// The helper ends on its own when its input closes; if it doesn't, it is stopped.
    public func stop() {
        lock.lock()
        let was = stopped
        stopped = true
        lock.unlock()
        if was { return }
        let handle = input.fileHandleForWriting
        let p = process
        writeQueue.async { try? handle.close() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2.5) {
            if p.isRunning { p.terminate() }
        }
    }
}

/// The connecting part both kinds of tab share: start the helper, send the settings, answer its
/// question about the server's key or certificate, wait for "ready".
final class NetLink: @unchecked Sendable {
    let helper = NetHelperProcess()
    private let lock = NSLock()
    private var waiter: CheckedContinuation<Void, Error>?
    private var connected = false
    /// Messages after "ready", on the reading thread.
    var onMessage: ((UInt8, Data) -> Void)?
    /// The helper ended after "ready".
    var onEnd: (() -> Void)?

    func connect(executable: URL, start: NetStart,
                 trustKey: @escaping @Sendable (HostKey?) async -> Bool,
                 trustCertificate: @escaping @Sendable (TlsCertificate) async -> Bool) async throws {
        helper.onMessage = { [weak self] type, payload in
            self?.route(type, payload, trustKey, trustCertificate)
        }
        helper.onEnd = { [weak self] in self?.helperEnded() }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            self.begin(cont, executable, start)
        }
    }

    private func begin(_ cont: CheckedContinuation<Void, Error>, _ executable: URL, _ start: NetStart) {
        lock.lock()
        waiter = cont
        lock.unlock()
        do {
            try helper.start(executable)
            helper.send(NetMessage.json(NetMessage.start, start))
        } catch {
            finish(NetFailure(message: L.t("net.helperStartFailed", error.localizedDescription)))
        }
    }

    private func finish(_ failure: NetFailure?) {
        lock.lock()
        let w = waiter
        waiter = nil
        if w != nil && failure == nil { connected = true }
        lock.unlock()
        if let failure { w?.resume(throwing: failure) } else { w?.resume() }
    }

    private var isConnected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return connected
    }

    private func answer(_ ok: Bool) {
        helper.send(NetMessage.frame(NetMessage.trust, Data([ok ? 1 : 0])))
    }

    private func route(_ type: UInt8, _ payload: Data,
                       _ trustKey: @escaping @Sendable (HostKey?) async -> Bool,
                       _ trustCertificate: @escaping @Sendable (TlsCertificate) async -> Bool) {
        switch type {
        case NetMessage.hostKey:
            let key = NetMessage.decode(NetHostKey.self, payload).map { HostKey(type: $0.type, fingerprint: $0.fingerprint) }
            Task { [weak self] in
                let ok = await trustKey(key)
                self?.answer(ok)
            }
        case NetMessage.certificate:
            guard let c = NetMessage.decode(NetCertificate.self, payload) else {
                answer(false)
                return
            }
            let cert = TlsCertificate(chain: c.chain, subject: c.subject, issuer: c.issuer)
            Task { [weak self] in
                let ok = await trustCertificate(cert)
                self?.answer(ok)
            }
        case NetMessage.ready:
            finish(nil)
        case NetMessage.failed:
            finish(NetMessage.decode(NetFailure.self, payload) ?? NetFailure(message: L.t("net.helperExited")))
        default:
            if isConnected { onMessage?(type, payload) }
        }
    }

    private func helperEnded() {
        if isConnected {
            onEnd?()
            return
        }
        // Ended before it connected and without saying why.
        let last = helper.log.last
        finish(NetFailure(message: L.t("net.helperExited") + (last.map { " (\($0))" } ?? "")))
    }
}

/// An SSH shell that runs in a network helper. The same use as SshShell: write, resize, onData,
/// onClose — and shown() for the output that is on the screen: the helper stops reading from the
/// server when `maxUnshown` bytes wait for it.
public final class RemoteShell: @unchecked Sendable {
    private let link = NetLink()
    private let lock = NSLock()
    // Bytes and the end are handed over one at a time, in order, also when they arrive before
    // the handlers are set.
    private let delivery = NSLock()
    private var dataHandler: (@Sendable (Data) -> Void)?
    private var closeHandler: (@Sendable (String?) -> Void)?
    private var early: [Data] = []
    private var ended = false
    private var endReason: String?
    private var endDelivered = false
    private var stopped = false
    private var size: (cols: Int, rows: Int)?
    /// Shown and not yet reported to the helper.
    private var unreported = 0

    /// The output on its way to the screen, at most.
    public static let maxUnshown = 256 * 1024
    /// Reported in portions, not at every key's echo. Less than `maxUnshown`, or the helper
    /// would wait for good.
    private static let reportEvery = 64 * 1024

    public init() {}

    public var onData: (@Sendable (Data) -> Void)? {
        get {
            delivery.lock()
            defer { delivery.unlock() }
            return dataHandler
        }
        set {
            delivery.lock()
            dataHandler = newValue
            if let newValue {
                for d in early { newValue(d) }
                early = []
            }
            delivery.unlock()
        }
    }

    /// The shell ended on its own (not after stop()): the reason, nil for an ordinary end.
    public var onClose: (@Sendable (String?) -> Void)? {
        get {
            delivery.lock()
            defer { delivery.unlock() }
            return closeHandler
        }
        set {
            delivery.lock()
            closeHandler = newValue
            let fire = ended && !endDelivered && newValue != nil
            if fire { endDelivered = true }
            let reason = endReason
            delivery.unlock()
            if fire { newValue?(reason) }
        }
    }

    /// Start a helper, connect and open the shell. `trust` decides on the server's key
    /// (nil: it could not be read). Throws NetFailure.
    public func connect(executable: URL, start: NetStart, trust: @escaping @Sendable (HostKey?) async -> Bool) async throws {
        link.onMessage = { [weak self] type, payload in self?.route(type, payload) }
        link.onEnd = { [weak self] in self?.finished(L.t("net.helperExited")) }
        do {
            try await link.connect(executable: executable, start: start, trustKey: trust, trustCertificate: { _ in true })
        } catch {
            link.helper.stop()
            throw error
        }
        // The window may have been resized while the connection was being made.
        if let s = lastSize, s.cols != start.cols || s.rows != start.rows { sendSize(s.cols, s.rows) }
    }

    private var lastSize: (cols: Int, rows: Int)? {
        lock.lock()
        defer { lock.unlock() }
        return size
    }

    private func route(_ type: UInt8, _ payload: Data) {
        switch type {
        case NetMessage.output:
            delivery.lock()
            if let h = dataHandler { h(payload) } else { early.append(payload) }
            delivery.unlock()
        case NetMessage.closed:
            let text = String(decoding: payload, as: UTF8.self)
            finished(text.isEmpty ? nil : text)
        default:
            break
        }
    }

    private func finished(_ reason: String?) {
        lock.lock()
        let quiet = stopped
        lock.unlock()
        if quiet { return }
        delivery.lock()
        if ended {
            delivery.unlock()
            return
        }
        ended = true
        endReason = reason
        let h = closeHandler
        if h != nil { endDelivered = true }
        delivery.unlock()
        h?(reason)
    }

    public func write(_ data: Data) {
        link.helper.send(NetMessage.frame(NetMessage.input, data))
    }

    /// `count` more bytes given to `onData` are on the screen.
    public func shown(_ count: Int) {
        lock.lock()
        unreported += count
        let report = unreported >= Self.reportEvery ? unreported : 0
        if report > 0 { unreported = 0 }
        lock.unlock()
        guard report > 0 else { return }
        var p = Data(capacity: 4)
        NetMessage.appendU32(&p, UInt32(clamping: report))
        link.helper.send(NetMessage.frame(NetMessage.shown, p))
    }

    public func resize(cols: Int, rows: Int) {
        lock.lock()
        size = (cols, rows)
        lock.unlock()
        sendSize(cols, rows)
    }

    private func sendSize(_ cols: Int, _ rows: Int) {
        let c = UInt16(clamping: cols), r = UInt16(clamping: rows)
        link.helper.send(NetMessage.frame(NetMessage.resize, Data([UInt8(c >> 8), UInt8(c & 0xff), UInt8(r >> 8), UInt8(r & 0xff)])))
    }

    /// End the shell and its helper. onClose is not called.
    public func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
        link.helper.stop()
    }
}

/// SFTP or FTP that runs in a network helper. Local files are opened here, in the app: the
/// helper gets and gives their bytes only.
public final class RemoteBackend: FileBackend, @unchecked Sendable {
    /// One call waiting for its reply.
    private final class Pending: @unchecked Sendable {
        let done = DispatchSemaphore(value: 0)
        var reply: NetReply?
        var onBytes: (@Sendable (Int64) -> Void)?
        // The local file of a transfer. Opened, used and closed under `io`.
        let io = NSLock()
        var fd: Int32 = -1
        /// A download creates its file when the first bytes arrive.
        var createAt: String?
        var created = false
        var over = false
        var localError: String?
    }

    /// Most bytes handed over in one message.
    static let maxPiece = 4 * 1024 * 1024

    private let link = NetLink()
    private let lock = NSLock()
    private var nextId: UInt32 = 1
    private var waiting: [UInt32: Pending] = [:]
    private var closed = false
    private var dead = false
    private var lostReported = false
    private var lostHandler: (@Sendable (String?) -> Void)?

    public var onLost: (@Sendable (String?) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return lostHandler }
        set { lock.lock(); lostHandler = newValue; lock.unlock() }
    }

    private init() {}

    /// Start a helper and connect. `trustKey` decides on an SFTP server's key (nil: it could
    /// not be read), `trustCertificate` on an FTPS certificate (asked only when
    /// `start.certCheck` is set). Throws NetFailure.
    public static func connect(executable: URL, start: NetStart,
                               trustKey: @escaping @Sendable (HostKey?) async -> Bool,
                               trustCertificate: (@Sendable (TlsCertificate) async -> Bool)? = nil) async throws -> RemoteBackend {
        let b = RemoteBackend()
        b.link.onMessage = { [weak b] type, payload in b?.route(type, payload) }
        b.link.onEnd = { [weak b] in b?.helperEnded() }
        do {
            try await b.link.connect(executable: executable, start: start, trustKey: trustKey,
                                     trustCertificate: trustCertificate ?? { _ in true })
        } catch {
            b.link.helper.stop()
            throw error
        }
        return b
    }

    // MARK: messages from the helper

    private func pending(_ payload: Data) -> (UInt32, Pending, [UInt8])? {
        let b = [UInt8](payload)
        guard let id = NetMessage.u32(b, 0) else { return nil }
        lock.lock()
        let p = waiting[id]
        lock.unlock()
        guard let p else { return nil }
        return (id, p, b)
    }

    private func route(_ type: UInt8, _ payload: Data) {
        switch type {
        case NetMessage.reply:
            guard let r = NetMessage.decode(NetReply.self, payload) else { return }
            lock.lock()
            let p = waiting[r.id]
            lock.unlock()
            guard let p else { return }
            p.reply = r
            p.done.signal()
        case NetMessage.chunk:
            guard let (id, p, b) = pending(payload), let offset = NetMessage.u64(b, 4) else { return }
            if store(p, b, from: 12, at: Int64(bitPattern: offset)) != nil {
                // The disk is full, say: the helper is told to stop; the caller gets this error.
                link.helper.send(NetMessage.withId(NetMessage.cancel, id))
            }
        case NetMessage.want:
            guard let (id, p, b) = pending(payload), let offset = NetMessage.u64(b, 4), let count = NetMessage.u32(b, 12) else { return }
            switch load(p, at: Int64(bitPattern: offset), count: min(Int(count), Self.maxPiece)) {
            case .success(let d): link.helper.send(NetMessage.withId(NetMessage.fileData, id, d))
            case .failure(let e): link.helper.send(NetMessage.withId(NetMessage.fileError, id, Data(e.text.utf8)))
            }
        case NetMessage.progress:
            guard let (_, p, b) = pending(payload), let n = NetMessage.u64(b, 4) else { return }
            p.onBytes?(Int64(bitPattern: n))
        case NetMessage.closed:
            let text = String(decoding: payload, as: UTF8.self)
            reportLost(text.isEmpty ? nil : text)
        default:
            break
        }
    }

    private struct LocalFailure: Error {
        var text: String
    }

    /// Write a piece of a download; nil, or the text of the error (also kept for the caller).
    private func store(_ p: Pending, _ b: [UInt8], from: Int, at offset: Int64) -> String? {
        p.io.lock()
        defer { p.io.unlock() }
        if p.over || p.localError != nil { return nil }
        if p.fd < 0, let path = p.createAt {
            p.fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
            if p.fd < 0 {
                p.localError = lastErrorText()
                return p.localError
            }
            p.created = true
        }
        guard p.fd >= 0, b.count > from else { return nil }
        var done = 0
        let total = b.count - from
        while done < total {
            let w = b.withUnsafeBytes { pwrite(p.fd, $0.baseAddress! + from + done, total - done, off_t(offset) + off_t(done)) }
            if w <= 0 {
                p.localError = lastErrorText()
                return p.localError
            }
            done += w
        }
        return nil
    }

    /// Read a piece of the file being uploaded.
    private func load(_ p: Pending, at offset: Int64, count: Int) -> Result<Data, LocalFailure> {
        p.io.lock()
        defer { p.io.unlock() }
        guard !p.over, p.fd >= 0 else { return .failure(LocalFailure(text: L.t("fileTab.canceled"))) }
        var buf = [UInt8](repeating: 0, count: max(0, count))
        let n = buf.withUnsafeMutableBytes { pread(p.fd, $0.baseAddress, $0.count, off_t(offset)) }
        if n < 0 { return .failure(LocalFailure(text: lastErrorText())) }
        return .success(Data(buf[0..<n]))
    }

    private func helperEnded() {
        lock.lock()
        dead = true
        let all = Array(waiting.values)
        lock.unlock()
        for p in all { p.done.signal() }
        reportLost(nil)
    }

    private func reportLost(_ reason: String?) {
        lock.lock()
        let first = !lostReported && !closed
        lostReported = true
        let h = lostHandler
        lock.unlock()
        if first { h?(reason) }
    }

    // MARK: calls

    private func call(_ p: Pending = Pending(), cancel: CancelFlag? = nil, _ make: (UInt32) -> NetRequest) throws -> NetReply {
        if let cancel, cancel.isCancelled { throw FilesError.canceled }
        lock.lock()
        if closed || dead {
            lock.unlock()
            throw FilesError.lost
        }
        let id = nextId
        nextId &+= 1
        waiting[id] = p
        lock.unlock()
        link.helper.send(NetMessage.json(NetMessage.request, make(id)))
        // After the request, so the helper knows the operation it is told to stop.
        cancel?.onCancel { [weak self] in self?.link.helper.send(NetMessage.withId(NetMessage.cancel, id)) }
        p.done.wait()
        lock.lock()
        waiting[id] = nil
        lock.unlock()
        guard let reply = p.reply else { throw cancel?.isCancelled == true ? FilesError.canceled : FilesError.lost }
        if let e = reply.error { throw e.filesError }
        return reply
    }

    public func home() throws -> String {
        try call { NetRequest(id: $0, op: .home) }.text ?? "/"
    }

    public func list(_ path: String) throws -> [RemoteEntry] {
        (try call { NetRequest(id: $0, op: .list, path: path) }.entries ?? []).map { $0.entry }
    }

    public func stat(_ path: String) throws -> RemoteKind? {
        try call { NetRequest(id: $0, op: .stat, path: path) }.kind.flatMap { RemoteKind(rawValue: $0) }
    }

    public func mkdir(_ path: String) throws {
        _ = try call { NetRequest(id: $0, op: .mkdir, path: path) }
    }

    public func rename(_ from: String, to: String) throws {
        _ = try call { NetRequest(id: $0, op: .rename, path: from, to: to) }
    }

    public func remove(_ path: String, isDir: Bool) throws {
        _ = try call { NetRequest(id: $0, op: .remove, path: path, isDir: isDir) }
    }

    public func chmod(_ path: String, mode: UInt) throws {
        _ = try call { NetRequest(id: $0, op: .chmod, path: path, mode: mode) }
    }

    public func download(_ remote: String, to local: URL, cancel: CancelFlag, onBytes: @escaping @Sendable (Int64) -> Void) throws {
        let p = Pending()
        p.onBytes = onBytes
        p.createAt = local.path
        var failure: Error?
        var total: Int64 = 0
        do {
            total = try call(p, cancel: cancel) { NetRequest(id: $0, op: .download, path: remote) }.bytes ?? 0
        } catch {
            failure = error
        }
        // No piece is written from here on; then the file is finished or removed.
        p.io.lock()
        p.over = true
        if failure == nil && p.localError == nil && p.fd < 0 {
            // An empty file: no piece ever came.
            p.fd = open(local.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
            if p.fd < 0 { p.localError = lastErrorText() } else { p.created = true }
        }
        if p.fd >= 0 {
            // A transfer that started over may have left more than the file has.
            if failure == nil && p.localError == nil { _ = ftruncate(p.fd, off_t(total)) }
            closeDescriptor(p.fd)
            p.fd = -1
        }
        let localError = p.localError
        if p.created && (failure != nil || localError != nil) { unlink(local.path) }
        p.io.unlock()
        if let localError { throw FilesError.local(localError) }
        if let failure { throw failure }
        onBytes(total)
    }

    public func upload(_ local: URL, to remote: String, cancel: CancelFlag, onBytes: @escaping @Sendable (Int64) -> Void) throws {
        let fd = open(local.path, O_RDONLY)
        if fd < 0 { throw FilesError.local(lastErrorText()) }
        let p = Pending()
        p.onBytes = onBytes
        p.fd = fd
        defer {
            p.io.lock()
            p.over = true
            closeDescriptor(fd)
            p.fd = -1
            p.io.unlock()
        }
        let size = FilesEngine.localSize(local)
        let reply = try call(p, cancel: cancel) { NetRequest(id: $0, op: .upload, path: remote, size: size) }
        if let n = reply.bytes { onBytes(n) }
    }

    public func close() {
        lock.lock()
        let was = closed
        closed = true
        let all = Array(waiting.values)
        lock.unlock()
        if was { return }
        // Whatever waits for the helper returns at once; the helper ends on its own.
        for p in all { p.done.signal() }
        link.helper.stop()
    }
}
