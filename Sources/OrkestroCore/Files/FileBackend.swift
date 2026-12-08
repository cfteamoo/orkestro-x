import Foundation

/// SFTP and FTP/FTPS behind one interface for the file tab (Orkestro's backends.ts).
/// Every method may block on the network: call them off the main thread (the transfer queue does).
public protocol FileBackend: AnyObject, Sendable {
    /// Folder opened first (home or the configured start folder).
    func home() throws -> String
    func list(_ path: String) throws -> [RemoteEntry]
    /// What a path is (links resolved); nil if it doesn't exist.
    func stat(_ path: String) throws -> RemoteKind?
    func mkdir(_ path: String) throws
    func rename(_ from: String, to: String) throws
    /// Files and empty folders (folders are emptied by the caller).
    func remove(_ path: String, isDir: Bool) throws
    func chmod(_ path: String, mode: UInt) throws
    /// Copy one file; `onBytes` gets the bytes done so far. Stops with `.canceled` when the flag is set.
    func download(_ remote: String, to local: URL, cancel: CancelFlag, onBytes: @escaping @Sendable (Int64) -> Void) throws
    func upload(_ local: URL, to remote: String, cancel: CancelFlag, onBytes: @escaping @Sendable (Int64) -> Void) throws
    /// Called when the connection drops on its own (not after close()).
    var onLost: (@Sendable (String?) -> Void)? { get set }
    func close()
}

/// A backend that can also move a file's bytes without opening the local file itself
/// (the network helper: the app reads and writes the user's files).
public protocol StreamBackend: FileBackend {
    func download(_ remote: String, into file: LocalFile, cancel: CancelFlag, onBytes: @escaping @Sendable (Int64) -> Void) throws
    /// `size`: the length of the file (FTP announces it to the server).
    func upload(_ file: LocalFile, size: Int64, to remote: String, cancel: CancelFlag, onBytes: @escaping @Sendable (Int64) -> Void) throws
}

/// Set from any thread to stop a transfer between two chunks.
public final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    private var hooks: [@Sendable () -> Void] = []

    public init() {}

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }

    public func cancel() {
        lock.lock()
        flag = true
        let h = hooks
        hooks.removeAll()
        lock.unlock()
        for f in h { f() }
    }

    /// Run `f` on cancel (at once if already cancelled) — e.g. close a socket that is blocked.
    public func onCancel(_ f: @escaping @Sendable () -> Void) {
        lock.lock()
        if flag {
            lock.unlock()
            f()
            return
        }
        hooks.append(f)
        lock.unlock()
    }
}

public enum FilesError: Error, Equatable, CustomStringConvertible {
    case canceled
    case notFound(String)
    case denied(String)
    case exists(String)
    case notEmpty(String)
    case noSpace
    case lost
    case local(String)
    case refused(String)
    case server(String)

    public var message: String {
        switch self {
        case .canceled: return L.t("fileTab.canceled")
        case .notFound(let p): return L.t("files.err.notFound", p)
        case .denied(let p): return L.t("files.err.denied", p)
        case .exists(let p): return L.t("files.err.exists", p)
        case .notEmpty(let p): return L.t("files.err.notEmpty", p)
        case .noSpace: return L.t("files.err.noSpace")
        case .lost: return L.t("files.err.lost")
        case .local(let s): return L.t("files.err.local", s)
        case .refused(let p): return L.t("files.err.failed", p)
        case .server(let s): return s
        }
    }

    public var description: String { message }
}

extension Error {
    /// Text for the file tab and transfer cards.
    public var filesMessage: String {
        if let e = self as? FilesError { return e.message }
        if let e = self as? SshError { return e.message }
        if let e = self as? FtpError { return e.message }
        return localizedDescription
    }
}
