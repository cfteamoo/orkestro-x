import Foundation

/// A file tab's files opened for editing: every save of the local copy goes to the server.
///
/// They belong to the tab, not to its connection: the copies, and the saves that have not been
/// sent, outlive a dropped connection and are sent once the tab is connected again. (Up to
/// 1.2-beta2 they belonged to the connection's `FilesEngine`: after Reconnect a save went
/// nowhere, and nothing said so.) Thread-safe; notices arrive on any thread.
public final class EditedFiles: @unchecked Sendable {
    /// What the user is told about a save.
    public struct Notice: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            /// There is no connection: the save goes to the server once there is one.
            case waiting
            /// The server did not take it (the error's text). It is sent again with the next
            /// save, and after a reconnect.
            case failed(String)
            /// A save that waited or failed is on the server now.
            case sent
        }
        /// The local copy (one notice at a time for each).
        public var file: URL
        public var name: String
        public var kind: Kind
    }

    /// Its values are read and changed under the lock.
    private final class File: @unchecked Sendable {
        let local: URL
        let remote: String
        let name: String
        /// The version (its modification time) the server has.
        var sent: Date?
        /// A version seen on the last check: it is sent once it stays the same for one more
        /// check (editors write in several steps).
        var seen: Date?
        /// A version not sent again by itself: it failed, or the user cancelled it…
        var skip: Date?
        /// …until this time (no answer from the server: tried again now and then).
        var retry: Date?
        /// The last save is not on the server, and the user was told.
        var troubled = false
        var sending = false

        init(local: URL, remote: String, name: String, sent: Date?) {
            self.local = local
            self.remote = remote
            self.name = name
            self.sent = sent
        }
    }

    /// Where the tab's copies are kept.
    public let folder: URL
    private let onNotice: @Sendable (Notice) -> Void
    private let interval: TimeInterval
    private let retryAfter: TimeInterval
    private let lock = NSLock()
    private var files: [File] = []
    private var engine: FilesEngine?
    private var timer: DispatchSourceTimer?
    private var closed = false

    public init(tmpRoot: URL, interval: TimeInterval = 0.6, retryAfter: TimeInterval = 15,
                onNotice: @escaping @Sendable (Notice) -> Void) {
        folder = tmpRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        self.interval = interval
        self.retryAfter = retryAfter
        self.onNotice = onNotice
    }

    deinit { timer?.cancel() }

    /// The tab's connection: the saves go through it. nil: there is none now.
    public func attach(_ engine: FilesEngine?) {
        lock.lock()
        self.engine = engine
        // What did not arrive is sent through the new connection.
        if engine != nil { for f in files where f.troubled { f.skip = nil; f.retry = nil } }
        lock.unlock()
    }

    /// From now on every save of `local` goes to `remote` (its version now is the server's).
    public func watch(local: URL, remote: String, name: String) {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        files.append(File(local: local, remote: remote, name: name, sent: Self.mtime(local)))
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        t.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(100))
        t.setEventHandler { [weak self] in self?.check() }
        timer = t
        t.resume()
    }

    /// Names of the files whose last save is not on the server (being sent now counts too).
    public var unsent: [String] {
        lock.lock()
        defer { lock.unlock() }
        return files.filter { f in
            if f.sending || f.troubled { return true }
            guard let m = Self.mtime(f.local) else { return false }
            return m != f.sent && m != f.skip
        }.map(\.name)
    }

    /// The tab is closed: nothing is sent any more, the copies go.
    public func close() {
        lock.lock()
        closed = true
        engine = nil
        files.removeAll()
        timer?.cancel()
        timer = nil
        lock.unlock()
        let dir = folder
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    static func mtime(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    private func check() {
        var notices: [Notice] = []
        var ready: [(file: File, version: Date, engine: FilesEngine)] = []
        lock.lock()
        for f in files where !f.sending {
            // Many editors save by replacing the file: a missing file is just mid-save.
            guard let m = Self.mtime(f.local), m != f.sent else { continue }
            if m == f.skip {
                guard engine != nil, let r = f.retry, r <= Date() else { continue }
            }
            if f.seen != m {
                f.seen = m
                continue
            }
            guard let engine else {
                f.skip = m
                f.retry = nil
                // Said once: an editor that saves by itself would repeat it all the time.
                if !f.troubled { notices.append(Notice(file: f.local, name: f.name, kind: .waiting)) }
                f.troubled = true
                continue
            }
            f.sending = true
            ready.append((f, m, engine))
        }
        lock.unlock()
        for n in notices { onNotice(n) }
        for r in ready {
            r.engine.uploadEdit(local: r.file.local, remote: r.file.remote, name: r.file.name) { [weak self] error in
                self?.finished(r.file, r.version, r.engine, error)
            }
        }
    }

    /// `version`: the one the upload was started for. A save made while it ran has a newer time
    /// and goes as the next one.
    private func finished(_ f: File, _ version: Date, _ through: FilesEngine, _ error: Error?) {
        var kind: Notice.Kind?
        lock.lock()
        f.sending = false
        if closed {
            lock.unlock()
            return
        }
        let wasTroubled = f.troubled
        f.retry = nil
        if let error {
            let e = error as? FilesError
            if engine !== through {
                // The connection went away under it. A new one, if there is one already, takes
                // the save on the next check.
                f.skip = engine == nil ? version : nil
                f.troubled = true
                if engine == nil, !wasTroubled { kind = .waiting }
            } else if e == .canceled {
                // The user's own cross in the transfer list.
                f.skip = version
            } else if e == .lost {
                f.skip = version
                f.retry = Date().addingTimeInterval(retryAfter)
                f.troubled = true
                if !wasTroubled { kind = .waiting }
            } else {
                f.skip = version
                f.troubled = true
                kind = .failed(error.filesMessage)
            }
        } else {
            f.sent = version
            f.skip = nil
            f.troubled = false
            if wasTroubled { kind = .sent }
        }
        lock.unlock()
        if let kind { onNotice(Notice(file: f.local, name: f.name, kind: kind)) }
    }
}
