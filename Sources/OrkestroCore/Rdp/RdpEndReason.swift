import Foundation

/// Why an RDP server closed a session that was working: the "error info" it sent, which the
/// helper passes on by FreeRDP's name for it ("ended: ERRINFO_IDLE_TIMEOUT 0x00000003").
public enum RdpEndReason {
    public enum Kind: String, CaseIterable, Sendable {
        /// Somebody logged on with this account from another computer.
        case otherLogon
        /// Disconnected on the server (an administrator, or a program there).
        case disconnected
        /// Logged off on the server by an administrator.
        case loggedOff
        case idle
        case timeLimit
        case memory
        case denied
        case license
        /// The user logged off or disconnected inside the session: nothing to explain.
        case byUser
        case unknown
    }

    static let kinds: [String: Kind] = [
        "ERRINFO_DISCONNECTED_BY_OTHER_CONNECTION": .otherLogon,
        "ERRINFO_RPC_INITIATED_DISCONNECT": .disconnected,
        "ERRINFO_RPC_INITIATED_LOGOFF": .loggedOff,
        "ERRINFO_IDLE_TIMEOUT": .idle,
        "ERRINFO_LOGON_TIMEOUT": .timeLimit,
        "ERRINFO_OUT_OF_MEMORY": .memory,
        "ERRINFO_SERVER_DENIED_CONNECTION": .denied,
        "ERRINFO_SERVER_INSUFFICIENT_PRIVILEGES": .denied,
        "ERRINFO_SERVER_FRESH_CREDENTIALS_REQUIRED": .denied,
        "ERRINFO_RPC_INITIATED_DISCONNECT_BY_USER": .byUser,
        "ERRINFO_LOGOFF_BY_USER": .byUser
    ]

    /// The name and the code of the helper's message (without "ended:"): "ERRINFO_X 0x0000000N".
    public static func parse(_ message: String) -> (name: String, code: String) {
        let parts = message.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        return (parts.first ?? "", parts.count > 1 ? parts[1] : "")
    }

    public static func kind(_ message: String) -> Kind {
        let name = parse(message).name.uppercased()
        if let k = kinds[name] { return k }
        return name.hasPrefix("ERRINFO_LICENSE") ? .license : .unknown
    }

    /// The line for the tab, in the current language; nil when there is nothing to say (the
    /// user ended the session themselves).
    public static func text(_ message: String) -> String? {
        let k = kind(message)
        switch k {
        case .byUser: return nil
        case .unknown:
            let p = parse(message)
            let shown = p.name.isEmpty || p.name == "ERRINFO_UNKNOWN" ? p.code : p.name
            return L.t("rdpEnd.unknown", shown)
        default: return L.t("rdpEnd.\(k.rawValue)")
        }
    }
}
