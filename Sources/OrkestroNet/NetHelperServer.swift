import Foundation
import OrkestroCore

#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// End the process at once, without the libraries' exit handlers: connections may still be
/// closing on other threads, and OpenSSL's clean-up at exit under them crashes. Nothing is lost:
/// every message is written to the output before send() returns.
private func endProcess() -> Never { _exit(0) }

/// The network helper's side: one SSH shell, or one SFTP / FTP connection, driven by messages
/// on its input (NetMessage). Runs in a process of its own, one per tab; the app keeps the
/// user's files, the saved passwords and the questions to the user.
public final class NetHelperServer: @unchecked Sendable {
    /// One file operation in progress.
    private final class FileOp: @unchecked Sendable {
        let id: UInt32
        let cancel = CancelFlag()
        let cond = NSCondition()
        /// One piece of an upload is asked for at a time (several connections may want one).
        let pulling = NSLock()
        var inbox: Data?
        var failure: String?
        var stopped = false
        // Progress: the last count and when it was last sent.
        var bytes: Int64 = 0
        var sentBytes: Int64 = -1
        var sentAt = Date.distantPast

        init(id: UInt32) { self.id = id }
    }

    private let inFd: Int32
    private let outFd: Int32
    private let outLock = NSLock()
    private let lock = NSLock()
    private let work = DispatchQueue(label: "orkestro.net-helper.work", attributes: .concurrent)
    private var conn: SshConnection?
    private var shell: SshShell?
    private var backend: StreamBackend?
    private var operations: [UInt32: FileOp] = [:]
    private var trustWaiter: ((Bool) -> Void)?
    private var trustAnswer: Bool?
    private var started = false

    public init(input: Int32 = 0, output: Int32 = 1) {
        inFd = input
        outFd = output
    }

    /// Read messages until the input closes (the app closed the tab or is gone), then end.
    public func run() -> Never {
        ProcessSignals.ignoreBrokenPipe()
        var reader = RdpFrameReader()
        var buf = [UInt8](repeating: 0, count: 256 * 1024)
        while true {
            let n = buf.withUnsafeMutableBytes { read(inFd, $0.baseAddress, $0.count) }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            reader.push(Data(buf[0..<n]))
            while let m = reader.next() { handle(m.type, m.payload) }
        }
        shutdown()
    }

    // MARK: messages from the app

    private func handle(_ type: UInt8, _ payload: Data) {
        switch type {
        case NetMessage.start:
            guard !started, let s = NetMessage.decode(NetStart.self, payload) else { return }
            started = true
            L.lang = Lang(rawValue: s.lang) ?? .en
            // Before anything is sent to or read from the server. Without the sandbox the app
            // asked for there is no connection.
            if let hidden = s.hidden, let why = NetSandbox.apply(hidden: hidden, kind: s.kind, port: s.port) {
                FileHandle.standardError.write(Data("orkestro: sandbox not applied: \(why)\n".utf8))
                fail(NetFailure(message: L.t("net.sandboxFailed")))
            }
            if s.kind == .ssh {
                work.async { self.startShell(s) }
            } else {
                Task { await self.startFiles(s) }
            }
        case NetMessage.trust:
            answerTrust(payload.first == 1)
        case NetMessage.input:
            currentShell()?.write(payload)
        case NetMessage.resize:
            let b = [UInt8](payload)
            guard b.count >= 4 else { return }
            currentShell()?.resize(cols: Int(b[0]) << 8 | Int(b[1]), rows: Int(b[2]) << 8 | Int(b[3]))
        case NetMessage.shown:
            guard let n = NetMessage.u32([UInt8](payload.prefix(4)), 0) else { return }
            currentShell()?.shown(Int(n))
        case NetMessage.request:
            guard let r = NetMessage.decode(NetRequest.self, payload) else { return }
            // Known before the work starts, so a cancel that follows at once finds it.
            let op = FileOp(id: r.id)
            lock.lock()
            operations[r.id] = op
            lock.unlock()
            work.async { self.perform(r, op) }
        case NetMessage.cancel:
            guard let id = NetMessage.u32([UInt8](payload.prefix(4)), 0), let op = operation(id) else { return }
            op.cancel.cancel()
            op.cond.lock()
            op.stopped = true
            op.cond.broadcast()
            op.cond.unlock()
        case NetMessage.fileData, NetMessage.fileError:
            guard let id = NetMessage.u32([UInt8](payload.prefix(4)), 0), let op = operation(id) else { return }
            let rest = payload.count > 4 ? Data(payload.dropFirst(4)) : Data()
            op.cond.lock()
            if type == NetMessage.fileData { op.inbox = rest } else { op.failure = String(decoding: rest, as: UTF8.self) }
            op.cond.broadcast()
            op.cond.unlock()
        default:
            break
        }
    }

    private func currentShell() -> SshShell? {
        lock.lock()
        defer { lock.unlock() }
        return shell
    }

    private func currentBackend() -> StreamBackend? {
        lock.lock()
        defer { lock.unlock() }
        return backend
    }

    private func operation(_ id: UInt32) -> FileOp? {
        lock.lock()
        defer { lock.unlock() }
        return operations[id]
    }

    // MARK: the question about the server's key or certificate

    /// Runs `f` with the app's answer: at once if it is already here.
    private func whenTrustAnswered(_ f: @escaping (Bool) -> Void) {
        lock.lock()
        if let a = trustAnswer {
            trustAnswer = nil
            lock.unlock()
            f(a)
            return
        }
        trustWaiter = f
        lock.unlock()
    }

    private func answerTrust(_ ok: Bool) {
        lock.lock()
        let w = trustWaiter
        trustWaiter = nil
        if w == nil { trustAnswer = ok }
        lock.unlock()
        w?(ok)
    }

    private func askTrust(_ question: Data) async -> Bool {
        send(question)
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            whenTrustAnswered { cont.resume(returning: $0) }
        }
    }

    private static func keyMessage(_ key: HostKey?) -> Data {
        guard let key else { return NetMessage.frame(NetMessage.hostKey) }
        return NetMessage.json(NetMessage.hostKey, NetHostKey(type: key.type, fingerprint: key.fingerprint))
    }

    // MARK: connecting

    private func startShell(_ s: NetStart) {
        let c = SshConnection(label: "ssh")
        do {
            try c.queue.sync { try c.connect(host: s.host, port: s.port, timeout: s.timeout, password: s.password) }
            let key: HostKey? = c.queue.sync { c.hostKey }
            send(Self.keyMessage(key))
            let answered = DispatchSemaphore(value: 0)
            let answer = Answer()
            whenTrustAnswered {
                answer.ok = $0
                answered.signal()
            }
            answered.wait()
            guard answer.ok else { throw SshError.hostKeyRejected }
            let sh = SshShell(conn: c)
            try c.queue.sync {
                try c.authenticate(user: s.user, password: s.password)
                try sh.open(cols: s.cols, rows: s.rows)
            }
            sh.onData = { [weak self] d in self?.send(NetMessage.frame(NetMessage.output, d)) }
            sh.maxUnshown = RemoteShell.maxUnshown
            sh.onClose = { [weak self] reason in
                self?.send(NetMessage.frame(NetMessage.closed, Data((reason ?? "").utf8)))
                endProcess()
            }
            lock.lock()
            conn = c
            shell = sh
            lock.unlock()
            send(NetMessage.frame(NetMessage.ready))
            c.queue.async { sh.run() }
        } catch {
            fail(error)
        }
    }

    private final class Answer: @unchecked Sendable {
        var ok = false
    }

    private func startFiles(_ s: NetStart) async {
        do {
            let b: StreamBackend
            if s.kind == .sftp {
                b = try await SftpBackend.connect(
                    .init(host: s.host, port: s.port, user: s.user, password: s.password, startDir: s.startDir, timeout: s.timeout)
                ) { key in
                    await self.askTrust(Self.keyMessage(key))
                }
            } else {
                let enc = FtpBackend.Encryption(rawValue: s.encryption ?? "") ?? .explicit
                var trust: (@Sendable (TlsCertificate) async -> Bool)?
                if s.certCheck && enc != .none {
                    trust = { cert in
                        await self.askTrust(NetMessage.json(
                            NetMessage.certificate, NetCertificate(chain: cert.chain, subject: cert.subject, issuer: cert.issuer)))
                    }
                }
                b = try await FtpBackend.connect(
                    .init(host: s.host, port: s.port, user: s.user, password: s.password, startDir: s.startDir,
                          encryption: enc, timeout: s.timeout),
                    trust: trust)
            }
            b.onLost = { [weak self] reason in
                self?.send(NetMessage.frame(NetMessage.closed, Data((reason ?? "").utf8)))
            }
            keep(b)
            send(NetMessage.frame(NetMessage.ready))
        } catch {
            fail(error)
        }
    }

    private func keep(_ b: StreamBackend) {
        lock.lock()
        backend = b
        lock.unlock()
    }

    private func fail(_ error: Error) -> Never {
        send(NetMessage.json(NetMessage.failed, NetFailure(error)))
        endProcess()
    }

    // MARK: file operations

    private func perform(_ r: NetRequest, _ op: FileOp) {
        var reply = NetReply(id: r.id)
        do {
            guard let b = currentBackend() else { throw FilesError.lost }
            switch r.op {
            case .home: reply.text = try b.home()
            case .list: reply.entries = try b.list(r.path).map { NetEntry($0) }
            case .stat: reply.kind = try b.stat(r.path)?.rawValue
            case .mkdir: try b.mkdir(r.path)
            case .rename: try b.rename(r.path, to: r.to ?? "")
            case .remove: try b.remove(r.path, isDir: r.isDir ?? false)
            case .chmod: try b.chmod(r.path, mode: r.mode ?? 0)
            case .download:
                let file = LocalFile.handedOver(.init(
                    write: { [unowned self] offset, bytes in
                        var p = Data(capacity: 12 + bytes.count)
                        NetMessage.appendU32(&p, r.id)
                        NetMessage.appendU64(&p, UInt64(offset))
                        p.append(bytes.bindMemory(to: UInt8.self))
                        self.send(NetMessage.frame(NetMessage.chunk, p))
                        return nil
                    },
                    read: { _, _ in (Data(), nil) }))
                try b.download(r.path, into: file, cancel: op.cancel) { [unowned self] n in self.progress(op, n) }
                reply.bytes = file.position
            case .upload:
                let file = LocalFile.handedOver(.init(
                    write: { _, _ in nil },
                    read: { [unowned self] offset, count in self.pull(op, offset: offset, count: count) }))
                try b.upload(file, size: r.size ?? 0, to: r.path, cancel: op.cancel) { [unowned self] n in self.progress(op, n) }
                reply.bytes = max(op.bytes, file.position)
            }
        } catch {
            reply.error = NetError(error)
        }
        lock.lock()
        operations[r.id] = nil
        lock.unlock()
        send(NetMessage.json(NetMessage.reply, reply))
    }

    /// Ask the app for the next piece of the file being uploaded and wait for it.
    private func pull(_ op: FileOp, offset: Int64, count: Int) -> (Data, String?) {
        op.pulling.lock()
        defer { op.pulling.unlock() }
        var p = Data(capacity: 12)
        NetMessage.appendU64(&p, UInt64(offset))
        NetMessage.appendU32(&p, UInt32(count))
        op.cond.lock()
        op.inbox = nil
        op.cond.unlock()
        send(NetMessage.withId(NetMessage.want, op.id, p))
        op.cond.lock()
        defer { op.cond.unlock() }
        while op.inbox == nil && op.failure == nil && !op.stopped { op.cond.wait() }
        if let f = op.failure { return (Data(), f) }
        if let d = op.inbox {
            op.inbox = nil
            return (d, nil)
        }
        return (Data(), L.t("fileTab.canceled"))
    }

    /// Bytes moved so far, to the app: not more often than ten times a second.
    private func progress(_ op: FileOp, _ n: Int64) {
        op.bytes = n
        let now = Date()
        guard n != op.sentBytes, now.timeIntervalSince(op.sentAt) >= 0.1 else { return }
        op.sentBytes = n
        op.sentAt = now
        var p = Data(capacity: 8)
        NetMessage.appendU64(&p, UInt64(max(0, n)))
        send(NetMessage.withId(NetMessage.progress, op.id, p))
    }

    // MARK: output and the end


    private func send(_ d: Data) {
        outLock.lock()
        defer { outLock.unlock() }
        d.withUnsafeBytes { p in
            guard let base = p.baseAddress else { return }
            var off = 0
            while off < p.count {
                let w = write(outFd, base + off, p.count - off)
                if w < 0 {
                    if errno == EINTR { continue }
                    // The app is gone.
                    endProcess()
                }
                off += w
            }
        }
    }

    /// The input closed: say goodbye to the server (a second at most) and end.
    private func shutdown() -> Never {
        lock.lock()
        let (sh, c, b) = (shell, conn, backend)
        lock.unlock()
        if let b { b.close() }
        if let c {
            sh?.stop()
            let done = DispatchSemaphore(value: 0)
            c.queue.async {
                c.setTimeout(1)
                c.closeNow()
                done.signal()
            }
            _ = done.wait(timeout: .now() + 1.5)
        }
        endProcess()
    }
}
