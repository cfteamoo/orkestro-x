import Foundation

// Numbers that come from files and servers are not to be trusted: Swift stops the program on an
// overflow or on a conversion out of range, so sums and conversions of such numbers go through here.

extension Int64 {
    /// A sum that stops at the type's limits instead of overflowing (sizes reported by servers).
    public func addingClamped(_ other: Int64) -> Int64 {
        let (sum, overflow) = addingReportingOverflow(other)
        if !overflow { return sum }
        return other > 0 ? .max : .min
    }
}

extension Double {
    /// The whole part as an Int, or nil when it is not a number or does not fit.
    public var safeInt: Int? {
        guard isFinite else { return nil }
        return Int(exactly: rounded(.towardZero))
    }
}
