import Foundation

/// The widths of the tabs in the strip (the owner's variant V, 0.88; here since 0.90, so tests
/// check it). Each tab is as wide as its name when they all fit in `room`. When they don't, the
/// longest give way first: their width comes down to one common mark, the shorter ones untouched
/// until the mark reaches them; then all are of one width, down to the narrowest each can be
/// (`least`: the icon); past that the widths are the least ones and the strip scrolls.
public enum TabFit {
    public static func widths(ideal: [Double], least: [Double], room: Double) -> [Double] {
        precondition(ideal.count == least.count)
        if ideal.reduce(0, +) <= room { return ideal }
        let low = zip(ideal, least).map { Swift.min($0, $1) }
        if low.reduce(0, +) >= room { return low }
        func capped(_ mark: Double) -> [Double] {
            ideal.indices.map { k in Swift.max(low[k], Swift.min(ideal[k], mark)) }
        }
        // The highest mark at which the row still fits.
        var lo = 0.0, hi = ideal.max() ?? 0
        for _ in 0..<50 {
            let mid = (lo + hi) / 2
            if capped(mid).reduce(0, +) <= room { lo = mid } else { hi = mid }
        }
        return capped(lo)
    }
}
