import Foundation

#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// The local side of one transfer: a file this process opens itself, or bytes handed over by
/// someone else. The network helper works the second way: the app reads and writes the user's
/// files and passes the bytes, so the helper needs no access to them.
/// Used by one transfer thread at a time, except put(at:) and take(at:): several connections move
/// parts of one large file with them.
public final class LocalFile: @unchecked Sendable {
    /// Bytes handed over instead of a file.
    public struct Handover {
        /// Write the bytes at an offset: nil, or the text of the error.
        public var write: (Int64, UnsafeRawBufferPointer) -> String?
        /// Up to `count` bytes from an offset (empty at the end of the file), or the text of the error.
        public var read: (Int64, Int) -> (Data, String?)

        public init(write: @escaping (Int64, UnsafeRawBufferPointer) -> String?,
                    read: @escaping (Int64, Int) -> (Data, String?)) {
            self.write = write
            self.read = read
        }
    }

    /// Asked for at once in the handover mode, whatever the size of one read.
    static let readAhead = 256 * 1024

    private let path: String?
    private let forWriting: Bool
    private let handover: Handover?
    private var fd: Int32 = -1
    private var finished = false
    /// Bytes written, or read by the transfer, so far.
    public private(set) var position: Int64 = 0
    private let partsLock = NSLock()
    // Handover reads: what has been fetched and not yet taken.
    private var ahead: [UInt8] = []
    private var aheadAt = 0
    private var fetched: Int64 = 0
    private var ended = false

    private init(path: String?, forWriting: Bool, handover: Handover?) {
        self.path = path
        self.forWriting = forWriting
        self.handover = handover
    }

    /// A file to create (or replace) with a download. Nothing is touched before begin().
    public static func writing(_ url: URL) -> LocalFile { LocalFile(path: url.path, forWriting: true, handover: nil) }

    /// A file to upload.
    public static func reading(_ url: URL) -> LocalFile { LocalFile(path: url.path, forWriting: false, handover: nil) }

    public static func handedOver(_ h: Handover) -> LocalFile { LocalFile(path: nil, forWriting: false, handover: h) }

    deinit { finish(ok: true) }

    /// Open the file: nil, or the text of the error. Safe to call twice.
    public func begin() -> String? {
        guard let path, fd < 0, !finished else { return nil }
        fd = forWriting ? open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o644) : open(path, O_RDONLY)
        return fd < 0 ? String(cString: strerror(errno)) : nil
    }

    /// Append the bytes: nil, or the text of the error.
    public func put(_ p: UnsafeRawPointer, _ n: Int) -> String? {
        if let handover {
            if let e = handover.write(position, UnsafeRawBufferPointer(start: p, count: n)) { return e }
            position += Int64(n)
            return nil
        }
        var off = 0
        while off < n {
            let w = write(fd, p + off, n - off)
            if w < 0 { return String(cString: strerror(errno)) }
            off += w
        }
        position += Int64(n)
        return nil
    }

    /// The next bytes, up to `n`: how many (0 at the end of the file), or the text of the error.
    public func take(_ p: UnsafeMutableRawPointer, _ n: Int) -> (Int, String?) {
        guard let handover else {
            let r = read(fd, p, n)
            if r < 0 { return (0, String(cString: strerror(errno))) }
            position += Int64(r)
            return (r, nil)
        }
        if aheadAt >= ahead.count && !ended {
            let (d, err) = handover.read(fetched, max(n, LocalFile.readAhead))
            if let err { return (0, err) }
            ahead = [UInt8](d)
            aheadAt = 0
            fetched += Int64(d.count)
            if d.isEmpty { ended = true }
        }
        let c = min(n, ahead.count - aheadAt)
        if c > 0 {
            let at = aheadAt
            ahead.withUnsafeBytes { src in p.copyMemory(from: src.baseAddress! + at, byteCount: c) }
            aheadAt += c
            position += Int64(c)
        }
        return (c, nil)
    }

    /// Write bytes at their place in the file: nil, or the text of the error. `position` counts them.
    public func put(_ p: UnsafeRawPointer, _ n: Int, at offset: Int64) -> String? {
        if let handover {
            if let e = handover.write(offset, UnsafeRawBufferPointer(start: p, count: n)) { return e }
        } else {
            var off = 0
            while off < n {
                let w = pwrite(fd, p + off, n - off, off_t(offset) + off_t(off))
                if w <= 0 { return String(cString: strerror(errno)) }
                off += w
            }
        }
        count(n)
        return nil
    }

    /// `n` bytes from a place in the file: nil, or the text of the error — also when the file has
    /// become shorter than that.
    public func take(_ p: UnsafeMutableRawPointer, _ n: Int, at offset: Int64) -> String? {
        var got = 0
        while got < n {
            var r = 0
            if let handover {
                let (d, err) = handover.read(offset + Int64(got), n - got)
                if let err { return err }
                r = min(d.count, n - got)
                if r > 0 { d.withUnsafeBytes { p.advanced(by: got).copyMemory(from: $0.baseAddress!, byteCount: r) } }
            } else {
                r = pread(fd, p + got, n - got, off_t(offset) + off_t(got))
                if r < 0 { return String(cString: strerror(errno)) }
            }
            if r == 0 { return String(cString: strerror(EIO)) }
            got += r
        }
        count(n)
        return nil
    }

    private func count(_ n: Int) {
        partsLock.lock()
        position += Int64(n)
        partsLock.unlock()
    }

    /// Back to the first byte, for one more try of the same transfer.
    public func startOver() {
        position = 0
        ahead = []
        aheadAt = 0
        fetched = 0
        ended = false
        guard fd >= 0 else { return }
        _ = lseek(fd, 0, SEEK_SET)
        if forWriting { _ = ftruncate(fd, 0) }
    }

    /// Close the file. A download that failed leaves no file behind.
    public func finish(ok: Bool) {
        if finished { return }
        finished = true
        guard let path, fd >= 0 else { return }
        _ = close(fd)
        fd = -1
        if forWriting && !ok { unlink(path) }
    }
}
