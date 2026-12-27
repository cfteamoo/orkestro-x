import Foundation

/// Attempts to drag a row while dragging in the tree is locked. One is likely the slip of the mouse
/// the lock is there for, and nothing is said; a second one soon after is meant, and the user is told
/// about the lock.
public struct DragAttempts: Equatable, Sendable {
    public static let within: TimeInterval = 30

    private var last: Date?

    public init() {}

    /// Another attempt. True: tell the user (the count then starts anew).
    public mutating func refused(at now: Date) -> Bool {
        if let last, now >= last, now.timeIntervalSince(last) <= Self.within {
            self.last = nil
            return true
        }
        last = now
        return false
    }
}
