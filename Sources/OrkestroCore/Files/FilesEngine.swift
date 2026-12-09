import Foundation

/// One row in the transfer list: a file or a whole folder.
public struct TransferInfo: Sendable, Identifiable, Equatable {
    public enum Direction: String, Sendable { case down, up }
    public enum Purpose: String, Sendable { case normal, open, edit }
    public enum State: String, Sendable { case queued, running, done, canceled, error }

    public let id: UUID
    public var direction: Direction
    public var name: String
    /// Local folder (downloads) or remote folder (uploads).
    public var target: String
    /// The local file or folder created by a download.
    public var local: URL?
    public var purpose: Purpose
    public var done: Int64 = 0
    public var total: Int64 = 0
    public var state: State = .queued
    public var error: String?
    public var startedAt: Date?

    public var finished: Bool { state == .done || state == .canceled || state == .error }
}

/// A file tab's connection: browsing, folder-aware transfers, open and edit in a local app.
/// Same behaviour as Orkestro's files/manager.ts. Thread-safe; events arrive on any thread.
public final class FilesEngine: @unchecked Sendable {
    struct Item {
        var remote: String
        var local: URL
        var size: Int64
    }

    final class Job: @unchecked Sendable {
        let id: UUID
        let cancelFlag = CancelFlag()
        let run: (Job) -> Void
        init(id: UUID, run: @escaping (Job) -> Void) {
            self.id = id
            self.run = run
        }
    }

    public let backend: FileBackend
    private let tmp: URL
    private let parallel: @Sendable () -> Int
    private let onEvent: @Sendable (TransferInfo) -> Void
    private let lock = NSLock()
    private var queue: [Job] = []
    private var running: [UUID: Job] = [:]
    private var closed = false
    private var edits: [EditWatch] = []
    private var editTimer: DispatchSourceTimer?
    private let browseQueue = DispatchQueue(label: "orkestro-x.files.browse")

    /// - parallel: how many transfers may run at the same time (1–4).
    public init(backend: FileBackend, tmpRoot: URL, parallel: @escaping @Sendable () -> Int,
                onEvent: @escaping @Sendable (TransferInfo) -> Void) {
        self.backend = backend
        tmp = tmpRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        self.parallel = parallel
        self.onEvent = onEvent
    }

    // MARK: browsing

    private func browse<T: Sendable>(_ f: @escaping @Sendable (FileBackend) throws -> T) async throws -> T {
        let b = backend
        return try await withCheckedThrowingContinuation { cont in
            browseQueue.async {
                do { cont.resume(returning: try f(b)) } catch { cont.resume(throwing: error) }
            }
        }
    }

    public func home() async throws -> String { try await browse { try $0.home() } }
    public func list(_ path: String) async throws -> [RemoteEntry] { try await browse { try $0.list(path) } }
    public func mkdir(_ path: String) async throws { try await browse { try $0.mkdir(path) } }
    public func rename(_ from: String, to: String) async throws { try await browse { try $0.rename(from, to: to) } }
    public func chmod(_ path: String, mode: UInt) async throws { try await browse { try $0.chmod(path, mode: mode) } }

    /// Delete files and folders (folders with everything inside).
    public func remove(_ paths: [(path: String, isDir: Bool)]) async throws {
        let items = paths.map { RemoveItem(path: $0.path, isDir: $0.isDir) }
        try await browse { b in
            func rm(_ path: String, _ dir: Bool) throws {
                if dir {
                    for e in try b.list(path) { try rm(RemotePath.join(path, e.name), e.kind == .dir) }
                }
                try b.remove(path, isDir: dir)
            }
            for p in items { try rm(p.path, p.isDir) }
        }
    }

    private struct RemoveItem: Sendable {
        var path: String
        var isDir: Bool
    }

    /// Names among `names` that already exist in the remote folder.
    public func existing(_ names: [String], in remoteDir: String) async throws -> [String] {
        let there = Set(try await list(remoteDir).map(\.name))
        return names.filter { there.contains($0) }
    }

    // MARK: queue

    private func enqueue(_ job: Job) {
        lock.lock()
        if closed {
            lock.unlock()
            job.cancelFlag.cancel()
            DispatchQueue.global().async { job.run(job) }
            return
        }
        queue.append(job)
        lock.unlock()
        pump()
    }

    private func pump() {
        lock.lock()
        let limit = min(4, max(1, parallel()))
        var start: [Job] = []
        while running.count < limit, !queue.isEmpty, !closed {
            let j = queue.removeFirst()
            running[j.id] = j
            start.append(j)
        }
        lock.unlock()
        for j in start {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                j.run(j)
                guard let self else { return }
                self.lock.lock()
                self.running[j.id] = nil
                self.lock.unlock()
                self.pump()
            }
        }
    }

    public func cancel(_ id: UUID) {
        lock.lock()
        if let j = running[id] {
            lock.unlock()
            j.cancelFlag.cancel()
            return
        }
        if let i = queue.firstIndex(where: { $0.id == id }) {
            let j = queue.remove(at: i)
            lock.unlock()
            j.cancelFlag.cancel()
            DispatchQueue.global().async { j.run(j) } // reports "canceled"
            return
        }
        lock.unlock()
    }

    /// One transfer row: `plan` lists the files (creating folders on the way); then they are
    /// copied one by one with combined progress. `after` gets nil on success, the error otherwise.
    @discardableResult
    func transfer(_ base: TransferInfo, plan: @escaping (FileBackend, inout TransferInfo) throws -> [Item],
                  copy: @escaping (FileBackend, Item, CancelFlag, @escaping @Sendable (Int64) -> Void) throws -> Void,
                  after: (@Sendable (Error?) -> Void)? = nil) -> UUID {
        let id = base.id
        let emit = onEvent
        emit(base)
        enqueue(Job(id: id) { [backend] job in
            var info = base
            let flag = job.cancelFlag
            if flag.isCancelled {
                info.state = .canceled
                emit(info)
                after?(FilesError.canceled)
                return
            }
            info.startedAt = Date()
            let progress = Throttle(info)
            do {
                let items = try plan(backend, &info)
                // Sizes are the server's word: a sum that can't overflow, negative ones count as 0.
                info.total = items.reduce(0) { $0.addingClamped(Swift.max(0, $1.size)) }
                info.state = .running
                emit(info)
                // The progress events carry this state and total (made before, they said
                // "queued" with no size, and the bar gave way to "queued" until the end).
                progress.restart(info)
                for it in items {
                    if flag.isCancelled { throw FilesError.canceled }
                    let before = info.done
                    try copy(backend, it, flag) { n in progress.update(before.addingClamped(n), emit) }
                    info.done = before.addingClamped(Swift.max(0, it.size))
                    progress.set(info.done)
                }
                info.state = .done
                emit(info)
                after?(nil)
            } catch {
                let canceled = flag.isCancelled || (error as? FilesError) == .canceled
                info.done = progress.current
                info.state = canceled ? .canceled : .error
                info.error = canceled ? nil : error.filesMessage
                emit(info)
                after?(canceled ? FilesError.canceled : error)
            }
        })
        return id
    }

    /// Throttled progress events (5 a second).
    final class Throttle: @unchecked Sendable {
        private let lock = NSLock()
        private var info: TransferInfo
        private var last = Date.distantPast
        init(_ i: TransferInfo) { info = i }
        func restart(_ i: TransferInfo) {
            lock.lock()
            info = i
            last = .distantPast
            lock.unlock()
        }
        var current: Int64 {
            lock.lock()
            defer { lock.unlock() }
            return info.done
        }
        func set(_ done: Int64) {
            lock.lock()
            info.done = done
            lock.unlock()
        }
        func update(_ done: Int64, _ emit: (TransferInfo) -> Void) {
            lock.lock()
            info.done = done
            let now = Date()
            let send = now.timeIntervalSince(last) > 0.2
            if send { last = now }
            let copy = info
            lock.unlock()
            if send { emit(copy) }
        }
    }

    // MARK: download / upload

    /// Download files and folders into a local folder (names that exist get " (2)").
    @discardableResult
    public func download(_ entries: [(path: String, entry: RemoteEntry)], to destDir: URL) -> [UUID] {
        entries.map { pair in
            let (path, entry) = pair
            let base = TransferInfo(id: UUID(), direction: .down, name: entry.name, target: destDir.path, purpose: .normal)
            return transfer(base, plan: { b, info in
                let fm = FileManager.default
                try? fm.createDirectory(at: destDir, withIntermediateDirectories: true)
                let taken = Set((try? fm.contentsOfDirectory(atPath: destDir.path)) ?? [])
                let name = RemoteFiles.freeName(RemoteFiles.safeLocalName(entry.name)) { taken.contains($0) }
                let local = destDir.appendingPathComponent(name)
                info.local = local
                var items: [Item] = []
                func walk(_ remote: String, _ localPath: URL, _ e: RemoteEntry) throws {
                    if e.isDirLike {
                        do {
                            try fm.createDirectory(at: localPath, withIntermediateDirectories: true)
                        } catch {
                            throw FilesError.local(error.localizedDescription)
                        }
                        for c in try b.list(remote) {
                            // A link to a folder inside the folder is not followed: it can lead
                            // back up, and the download would go round and round until the
                            // path is too long. (A link picked by the user itself is followed.)
                            if c.kind == .link && c.isDirLike { continue }
                            try walk(RemotePath.join(remote, c.name), localPath.appendingPathComponent(RemoteFiles.safeLocalName(c.name)), c)
                        }
                    } else {
                        items.append(Item(remote: remote, local: localPath, size: e.size))
                    }
                }
                try walk(path, local, entry)
                return items
            }, copy: { b, it, flag, onBytes in
                try b.download(it.remote, to: it.local, cancel: flag, onBytes: onBytes)
            })
        }
    }

    /// Upload local files and folders into a remote folder (existing files are replaced).
    @discardableResult
    public func upload(_ locals: [URL], to remoteDir: String, after: (@Sendable (Error?) -> Void)? = nil) -> [UUID] {
        locals.map { lp in
            let base = TransferInfo(id: UUID(), direction: .up, name: lp.lastPathComponent, target: remoteDir, purpose: .normal)
            return transfer(base, plan: { b, _ in
                var items: [Item] = []
                let fm = FileManager.default
                func walk(_ local: URL, _ remote: String) throws {
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: local.path, isDirectory: &isDir) else {
                        throw FilesError.local(local.lastPathComponent)
                    }
                    if isDir.boolValue {
                        if try b.stat(remote) != .dir { try b.mkdir(remote) }
                        let names = (try? fm.contentsOfDirectory(atPath: local.path)) ?? []
                        for n in names.sorted() { try walk(local.appendingPathComponent(n), RemotePath.join(remote, n)) }
                    } else {
                        let size = FilesEngine.localSize(local)
                        items.append(Item(remote: remote, local: local, size: size))
                    }
                }
                try walk(lp, RemotePath.join(remoteDir, lp.lastPathComponent))
                return items
            }, copy: { b, it, flag, onBytes in
                try b.upload(it.local, to: it.remote, cancel: flag, onBytes: onBytes)
            }, after: after)
        }
    }

    // MARK: open / edit

    /// Download to a temporary folder; the caller opens it. For editing, every save of the local
    /// file uploads it back (until the tab is closed). Returns the local file.
    public func fetchForOpening(_ remote: String, entry: RemoteEntry, edit: Bool) async throws -> URL {
        let dir = tmp.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            throw FilesError.local(L.t("files.errors.temp-folder"))
        }
        let local = dir.appendingPathComponent(RemoteFiles.safeLocalName(entry.name))
        let base = TransferInfo(id: UUID(), direction: .down, name: entry.name, target: "", purpose: edit ? .edit : .open)
        let size = entry.size
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            transfer(base, plan: { _, info in
                info.local = local
                return [Item(remote: remote, local: local, size: size)]
            }, copy: { b, it, flag, onBytes in
                try b.download(it.remote, to: it.local, cancel: flag, onBytes: onBytes)
            }, after: { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            })
        }
        return local
    }

    /// Upload every save of an opened file back to the server.
    public func watchEdits(local: URL, remote: String, name: String) {
        let w = EditWatch(local: local, remote: remote, name: name, mtime: Self.mtime(local))
        lock.lock()
        edits.append(w)
        if editTimer == nil && !closed {
            let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            t.schedule(deadline: .now() + 0.6, repeating: 0.6)
            t.setEventHandler { [weak self] in self?.checkEdits() }
            editTimer = t
            t.resume()
        }
        lock.unlock()
    }

    final class EditWatch: @unchecked Sendable {
        let local: URL
        let remote: String
        let name: String
        var mtime: Date?
        /// Changed on the last check: uploaded once it stays the same for one more check
        /// (editors write in several steps).
        var pending: Date?
        init(local: URL, remote: String, name: String, mtime: Date?) {
            self.local = local
            self.remote = remote
            self.name = name
            self.mtime = mtime
        }
    }

    public static func localSize(_ url: URL) -> Int64 {
        guard let v = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] else { return 0 }
        if let n = v as? NSNumber { return n.int64Value }
        if let n = v as? UInt64 { return Int64(n) }
        if let n = v as? Int { return Int64(n) }
        return 0
    }

    static func mtime(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    private func checkEdits() {
        lock.lock()
        let list = edits
        lock.unlock()
        for w in list {
            // Many editors save by replacing the file: a missing file is just mid-save.
            guard let m = Self.mtime(w.local) else { continue }
            if m == w.mtime { continue }
            if w.pending != m {
                w.pending = m
                continue
            }
            w.mtime = m
            w.pending = nil
            uploadEdit(w)
        }
    }

    private func uploadEdit(_ w: EditWatch) {
        let size = Self.localSize(w.local)
        let base = TransferInfo(id: UUID(), direction: .up, name: w.name, target: w.remote, purpose: .edit)
        transfer(base, plan: { _, _ in [Item(remote: w.remote, local: w.local, size: size)] },
                 copy: { b, it, flag, onBytes in try b.upload(it.local, to: it.remote, cancel: flag, onBytes: onBytes) })
    }

    // MARK: life

    public func close() {
        lock.lock()
        closed = true
        let active = Array(running.values)
        let waiting = queue
        queue.removeAll()
        editTimer?.cancel()
        editTimer = nil
        edits.removeAll()
        lock.unlock()
        for j in active { j.cancelFlag.cancel() }
        // Waiting rows report "canceled" (and wake whoever waits for them).
        for j in waiting {
            j.cancelFlag.cancel()
            DispatchQueue.global().async { j.run(j) }
        }
        backend.close()
        let dir = tmp
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
            try? FileManager.default.removeItem(at: dir)
        }
    }
}
