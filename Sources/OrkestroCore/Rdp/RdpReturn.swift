import Foundation

/// An RDP session that was working and dropped — the network, the VPN, the server's own line — is
/// brought back by its tab, as in Orkestro W: up to 5 attempts, one every 5 seconds, with the same
/// login (the server puts the user back into the session left open).
///
/// Orkestro W makes its attempts whether or not there is anything to connect through. Here they
/// are kept for when there is: without a network or its VPN a tab waits, up to 10 minutes. It
/// never dials the VPN itself (the owner, 23.12): "Reconnect" on one tab brings it up, or the user
/// does in any other way, and every tab that waits for it connects.
///
/// This is only the plan — what to do next; the tab does it (Sessions). Times are seconds of a
/// clock that stands still while the Mac sleeps: after a night the tabs still wait.
public struct RdpReturn: Equatable, Sendable {
    public static let attempts = 5
    /// From the start of one attempt to the next.
    public static let interval: TimeInterval = 5
    /// How long a tab waits for the network or its VPN. Not for ever: hours later it would take
    /// the session away from wherever the user went on with it.
    public static let patience: TimeInterval = 600
    /// A session that holds this long is a good one. One that drops sooner again goes on with the
    /// attempts it had: a server that throws everybody out is not tried without end.
    static let settled: TimeInterval = 60

    public enum Need: Equatable, Sendable {
        case network
        case vpn(String)
    }

    public enum Next: Equatable, Sendable {
        /// Nothing to connect through: look again in a moment.
        case wait(Need)
        /// Too soon after the last attempt: so many seconds more.
        case pause(TimeInterval)
        /// Attempt number n of `attempts`, now.
        case attempt(Int)
        /// It did not come in time — or, with nil, no attempt succeeded.
        case giveUp(Need?)
    }

    private var made = 0
    private var lastAttempt: TimeInterval?
    private var waitingSince: TimeInterval?
    private var connectedAt: TimeInterval?

    public init() {}

    /// The session dropped.
    public mutating func dropped(now: TimeInterval) {
        let held = connectedAt.map { now - $0 } ?? .infinity
        if held >= Self.settled {
            made = 0
            lastAttempt = nil
        }
        connectedAt = nil
        waitingSince = nil
    }

    /// An attempt brought the session back.
    public mutating func connected(now: TimeInterval) { connectedAt = now }

    /// `need`: what is missing right now.
    public mutating func next(need: Need?, now: TimeInterval) -> Next {
        if let need {
            let since = waitingSince ?? now
            waitingSince = since
            return now - since >= Self.patience ? .giveUp(need) : .wait(need)
        }
        if waitingSince != nil {
            // It is there again: what was tried without it does not count.
            waitingSince = nil
            made = 0
            lastAttempt = nil
        }
        if let last = lastAttempt, now - last < Self.interval { return .pause(Self.interval - (now - last)) }
        guard made < Self.attempts else { return .giveUp(nil) }
        made += 1
        lastAttempt = now
        return .attempt(made)
    }

    /// Did a working session drop, or was it ended? `error` is the helper's own text about the
    /// line. A session the server ended with a reason (another logon, an administrator, the idle
    /// limit) or in good order (a logoff) has none, or never comes here (RdpEndReason).
    public static func isDrop(_ error: String?) -> Bool {
        guard let error, !error.isEmpty else { return false }
        switch ErrorExplain.key(error) {
        case .otherSession, .license: return false
        default: return !isRefusal(error)
        }
    }

    /// The server refused this login. The attempts end: the same password again and again would
    /// lock the account.
    public static func isRefusal(_ error: String?) -> Bool {
        switch ErrorExplain.key(error) {
        case .auth, .locked, .expired, .disabled, .noRight: return true
        default: return false
        }
    }
}
