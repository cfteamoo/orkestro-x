import Foundation
import OrkestroCore

/// How one file is shared out among several connections. The first one starts with all of
/// it; each that joins takes the second half of the largest part still ahead, and so does one that
/// has finished its own. The parts are long, so that every connection reads or writes on without a
/// stop, and a slow connection never holds up the end.
/// A connection that is lost leaves its part to the others.
final class SplitPlan: @unchecked Sendable {
    /// A part of the file, used by one connection at a time.
    final class Part: @unchecked Sendable {
        let start: Int64
        /// Moved so far.
        fileprivate(set) var pos: Int64
        /// Being moved right now, up to here: not given away.
        fileprivate var claimed: Int64
        fileprivate var end: Int64
        fileprivate var taken = true

        fileprivate init(_ from: Int64, _ to: Int64) {
            start = from
            pos = from
            claimed = from
            end = to
        }
    }

    /// Less than twice this is not shared any more.
    static let least: Int64 = 64 * 1024

    private let cond = NSCondition()
    private var parts: [Part] = []
    private var tail: Part?
    private var workers = 0
    private var most = 0
    private var stopped: Error?
    private var lastLoss: Error?
    private let progressLock = NSLock()
    private var told: Int64 = 0

    /// `tail`: so many bytes at the end are moved after all the others. An upload that breaks off
    /// then never leaves a file of the full size.
    init(size: Int64, tail: Int64 = 0) {
        let end = max(0, size - tail)
        let p = Part(0, end)
        p.taken = false
        parts = [p]
        if end < size { self.tail = Part(end, size) }
    }

    /// A connection comes in. False: nothing is left for it.
    func join() -> Bool {
        cond.lock()
        defer { cond.unlock() }
        if stopped != nil || finished { return false }
        workers += 1
        most = max(most, workers)
        return true
    }

    /// The next part for a connection that has none; waits while others may still leave one.
    /// nil: the file is done, or the transfer has stopped.
    func next() -> Part? {
        cond.lock()
        defer { cond.unlock() }
        while true {
            if stopped != nil { return nil }
            if let p = parts.first(where: { !$0.taken && $0.pos < $0.end }) {
                p.taken = true
                p.claimed = p.pos
                return p
            }
            if parts.allSatisfy({ $0.pos >= $0.end }) {
                guard let t = tail else {
                    cond.broadcast()
                    return nil
                }
                tail = nil
                parts.append(t)
                return t
            }
            if let p = parts.max(by: { $0.end - $0.claimed < $1.end - $1.claimed }), p.end - p.claimed >= 2 * Self.least {
                let half = Part(p.claimed + (p.end - p.claimed) / 2, p.end)
                p.end = half.start
                parts.append(half)
                return half
            }
            cond.wait()
        }
    }

    /// How many bytes to move now from `part.pos`: up to `n`, 0 at the part's end. Less towards the
    /// end of the file: the others don't wait long there for what a slow connection has taken on.
    func claim(_ part: Part, _ n: Int) throws -> Int {
        cond.lock()
        defer { cond.unlock() }
        if let stopped { throw stopped }
        let step = min(Int64(n), max(Self.least, leftNow / 16))
        part.claimed = max(part.claimed, min(part.end, part.pos + step))
        return Int(part.claimed - part.pos)
    }

    func moved(_ part: Part, _ n: Int) {
        cond.lock()
        part.pos += Int64(n)
        if part.pos >= part.end { cond.broadcast() }
        cond.unlock()
    }

    /// Tell the progress, one call at a time and never less than before.
    func tell(_ n: Int, _ onBytes: (Int64) -> Void) {
        progressLock.lock()
        told += Int64(n)
        onBytes(told)
        progressLock.unlock()
    }

    /// A connection goes, leaving its unfinished part. A lost one leaves the work to the others;
    /// any other error (no space, no permission) ends the transfer.
    func leave(_ part: Part?, _ error: Error?) {
        cond.lock()
        workers -= 1
        if let part {
            part.taken = false
            part.claimed = part.pos
        }
        if let error, stopped == nil {
            lastLoss = error
            if (error as? FilesError) != .lost || workers == 0 { stopped = error }
        }
        cond.broadcast()
        cond.unlock()
    }

    func stop(_ error: Error) {
        cond.lock()
        if stopped == nil { stopped = error }
        cond.broadcast()
        cond.unlock()
    }

    /// Wait until every connection has gone; throws what stopped the transfer.
    func waitAll() throws {
        cond.lock()
        defer { cond.unlock() }
        while workers > 0 { cond.wait() }
        if finished { return }
        throw stopped ?? lastLoss ?? FilesError.lost
    }

    private var finished: Bool { tail == nil && parts.allSatisfy { $0.pos >= $0.end } }

    /// Most connections at a time.
    var mostWorkers: Int {
        cond.lock()
        defer { cond.unlock() }
        return most
    }

    /// Bytes not moved yet.
    var left: Int64 {
        cond.lock()
        defer { cond.unlock() }
        return leftNow
    }

    private var leftNow: Int64 { parts.reduce(0) { $0 + $1.end - $1.pos } + (tail.map { $0.end - $0.pos } ?? 0) }

    /// The file is complete from its beginning up to here.
    var whole: Int64 {
        cond.lock()
        defer { cond.unlock() }
        var at: Int64 = 0
        for p in parts.sorted(by: { $0.start < $1.start }) {
            if p.start > at { break }
            at = max(at, p.pos)
            if p.pos < p.end { break }
        }
        return at
    }
}
