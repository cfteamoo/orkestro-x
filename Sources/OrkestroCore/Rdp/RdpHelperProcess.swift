import Foundation
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// One RDP helper process (FreeRDP): starts it, reads its messages, writes input to it.
/// Events arrive on the process's own queue, in order.
public final class RdpHelperProcess: @unchecked Sendable {
    public struct Launch: Sendable {
        public var executable: URL
        public var host: String
        public var port: Int
        public var user: String
        public var domain: String
        public var password: String
        public var width: Int
        public var height: Int
        /// ORK_RDP_OPTS.
        public var options: String
        /// The helper's sandbox (macOS): the one folder it may write to, and the folders it may
        /// not read (the connections, the key). nil: no sandbox.
        public var writable: String?
        public var hidden: [String]

        public init(executable: URL, host: String, port: Int, user: String, domain: String, password: String,
                    width: Int, height: Int, options: String, writable: String? = nil, hidden: [String] = []) {
            self.executable = executable
            self.host = host
            self.port = port
            self.user = user
            self.domain = domain
            self.password = password
            self.width = width
            self.height = height
            self.options = options
            self.writable = writable
            self.hidden = hidden
        }
    }

    public let queue = DispatchQueue(label: "orkestro-x.rdp-helper")
    private let writeQueue = DispatchQueue(label: "orkestro-x.rdp-helper.write")
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let errors = Pipe()
    private var reader = RdpFrameReader()
    private let lock = NSLock()
    private var logLines: [String] = []
    private var errText = ""
    private var stopped = false
    // Both must happen before the exit is reported: the process ended and its output is read.
    private var eofSeen = false
    private var exitStatus: Int32?
    private var exitReported = false

    /// Every message from the helper.
    public var onEvent: (@Sendable (RdpEvent) -> Void)?
    /// The process ended: exit status and the last lines it wrote to stderr.
    public var onExit: (@Sendable (Int32, [String]) -> Void)?

    public init() {}

    /// Last lines of the helper's own log (stderr), for an error message.
    public var log: [String] {
        lock.lock()
        defer { lock.unlock() }
        return logLines
    }

    public func start(_ l: Launch) throws {
        process.executableURL = l.executable
        process.arguments = [l.host, String(l.port), l.user, l.domain, String(l.width), String(l.height)]
        process.environment = Self.environment(for: l, from: ProcessInfo.processInfo.environment)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors

        process.terminationHandler = { [weak self] p in
            guard let self else { return }
            let status = p.terminationStatus
            self.queue.async {
                self.exitStatus = status
                self.reportExitIfDone()
            }
            // Should the output never close, report the exit anyway.
            self.queue.asyncAfter(deadline: .now() + 1) {
                self.eofSeen = true
                self.reportExitIfDone()
            }
        }
        ProcessSignals.ignoreBrokenPipe()
        try process.run()
        // The helper's output and its log are read by threads of their own (PipeReading says why).
        PipeReading.start(output, onData: { [weak self] d in
            guard let self else { return }
            self.queue.async { self.consume(d) }
        }, onEnd: { [weak self] in
            guard let self else { return }
            self.queue.async {
                self.eofSeen = true
                self.reportExitIfDone()
            }
        })
        PipeReading.start(errors, size: 16 * 1024, onData: { [weak self] d in
            self?.addLog(String(decoding: d, as: UTF8.self))
        })
        // The password is the first message on the helper's input. It is in neither the
        // arguments nor the environment: other programs of the same user can read both (ps).
        send(RdpProtocol.password(l.password))
    }

    /// What the helper needs of the app's environment (its home and temporary folders, the
    /// language) and the settings of the connection. Nothing else is passed on — the address of
    /// the SSH agent, say, or whatever the app was started with.
    static let inherited: Set<String> = ["HOME", "TMPDIR", "USER", "LOGNAME", "PATH", "LANG", "LC_ALL", "LC_CTYPE",
                                         "__CF_USER_TEXT_ENCODING"]

    static func environment(for l: Launch, from parent: [String: String]) -> [String: String] {
        var env = parent.filter { inherited.contains($0.key) }
        env["ORK_RDP_OPTS"] = l.options
        env["ORK_RDP_BOX"] = l.writable
        env["ORK_RDP_HIDE"] = l.writable == nil ? nil : l.hidden.joined(separator: "\n")
        env["WLOG_LEVEL"] = "INFO"
        return env
    }

    /// On the queue: the last messages have gone through, then the exit.
    private func reportExitIfDone() {
        guard eofSeen, let status = exitStatus, !exitReported else { return }
        exitReported = true
        onExit?(status, log)
    }

    private func consume(_ d: Data) {
        reader.push(d)
        while let m = reader.next() {
            onEvent?(RdpProtocol.event(type: m.type, payload: m.payload))
        }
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

    /// Send messages (RdpProtocol) to the helper; never blocks the caller.
    public func send(_ data: Data) {
        writeQueue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let gone = self.stopped
            self.lock.unlock()
            if gone { return }
            do {
                try self.input.fileHandleForWriting.write(contentsOf: data)
            } catch {
                // The helper is gone; its exit is reported separately.
            }
        }
    }

    public func stop() {
        lock.lock()
        let was = stopped
        stopped = true
        lock.unlock()
        if was { return }
        // The helper ends on its own when its input closes; if it doesn't, it is stopped.
        writeQueue.async { [input] in try? input.fileHandleForWriting.close() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { [process] in
            if process.isRunning { process.terminate() }
        }
    }

    public var isRunning: Bool { process.isRunning }
}

/// Reads a pipe from a helper process to its end, on a thread of its own with plain read().
/// Not FileHandle.readabilityHandler: that is a dispatch source on the descriptor, and taking
/// it off when the pipe ends, while the event loop may still hold an event for it, crashed
/// inside libdispatch on Linux now and then (signal 11 in _dispatch_event_loop_drain, seen in
/// the tests of 0.62). The network helper's messages have been read this way since 0.52.
enum PipeReading {
    /// `onData` for every piece, in order, then `onEnd` once — both on the reading thread.
    static func start(_ pipe: Pipe, size: Int = 256 * 1024, onData: @escaping (Data) -> Void, onEnd: @escaping () -> Void = {}) {
        let fd = pipe.fileHandleForReading.fileDescriptor
        Thread.detachNewThread {
            var buf = [UInt8](repeating: 0, count: size)
            while true {
                let n = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { break }
                onData(Data(buf[0..<n]))
            }
            // The pipe object is kept by the thread, so the descriptor stays open while it reads.
            _ = pipe
            onEnd()
        }
    }
}

/// Writing to a process or socket that has gone away must be an error, not SIGPIPE (which ends
/// the app).
public enum ProcessSignals {
    private static let once: Void = { _ = signal(SIGPIPE, SIG_IGN) }()
    public static func ignoreBrokenPipe() { _ = once }
}
