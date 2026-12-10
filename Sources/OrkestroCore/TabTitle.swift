import Foundation

/// The name of a tab opened with "Connect As…": the connection's name with the user typed for
/// it, "Server (user9)".
public enum TabTitle {
    /// The user as shown: without the domain of "DOMAIN\user" (or "DOMAIN/user").
    public static func shownUser(_ user: String) -> String {
        let u = user.trimmingCharacters(in: .whitespaces)
        if let i = u.lastIndex(where: { $0 == "\\" || $0 == "/" }), u.index(after: i) != u.endIndex {
            return String(u[u.index(after: i)...])
        }
        return u
    }

    public static func withUser(_ name: String, user: String) -> String {
        let u = shownUser(user)
        return u.isEmpty ? name : "\(name) (\(u))"
    }
}
