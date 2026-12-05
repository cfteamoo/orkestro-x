import Foundation

/// Plain explanations for raw connection errors (FreeRDP error names, system error codes) —
/// the rules of Orkestro's src/shared/errors.ts, without its FTP reply codes (FTP errors have
/// their own texts here). The raw text stays available as details; the user first sees one
/// plain line (`L.t("errors.<key>")`).
public enum ErrorExplain {
    public enum Key: String, CaseIterable, Sendable {
        case locked, expired, disabled, noRight, auth, dns, refused, unreachable, timeout, reset, nla, tls, license, otherSession
    }

    /// Checked in order: the more specific first (a locked account is also a failed login).
    /// Every pattern is compared without regard to case.
    static let rules: [(patterns: [String], key: Key)] = [
        (["ACCOUNT_LOCKED_OUT", "account locked", "account is locked"], .locked),
        (["PASSWORD_EXPIRED", "PASSWORD_MUST_CHANGE", "PASSWORD_CERTAINLY_EXPIRED", "password expired", "password has expired"], .expired),
        (["ACCOUNT_DISABLED", "ACCOUNT_EXPIRED"], .disabled),
        (["ACCOUNT_RESTRICTION", "LOGON_TYPE_NOT_GRANTED", "INSUFFICIENT_PRIVILEGES"], .noRight),
        (["LOGON_FAILURE", "WRONG_PASSWORD", "AUTHENTICATION_FAILED", "NO_OR_MISSING_CREDENTIALS",
          "All configured authentication methods failed", "Login incorrect", "Login authentication failed"], .auth),
        (["DNS_NAME_NOT_FOUND", "ENOTFOUND", "EAI_AGAIN", "EAI_NONAME", "getaddrinfo"], .dns),
        (["ECONNREFUSED"], .refused),
        (["EHOSTUNREACH", "ENETUNREACH", "EHOSTDOWN", "ENETDOWN"], .unreachable),
        (["ETIMEDOUT", "Timed out while waiting for handshake", "Timeout (control socket)", "ERRCONNECT_CONNECT_FAILED",
          "CONNECT_TRANSPORT_FAILED"], .timeout),
        (["ECONNRESET", "EPIPE", "socket hang up"], .reset),
        (["HYBRID_REQUIRED_BY_SERVER", "SECURITY_NEGO_CONNECT_FAILED", "SSL_REQUIRED_BY_SERVER", "SSL_NOT_ALLOWED_BY_SERVER"], .nla),
        (["TLS_CONNECT_FAILED", "certificate", "SSL routines", "wrong version number"], .tls),
        (["ERRINFO_LICENSE", "LICENSING_FAILED"], .license),
        (["DISCONNECTED_BY_OTHERCONNECTION", "DISCONNECTED_BY_OTHER_CONNECTION"], .otherSession)
    ]

    /// The explanation for a raw error text, or nil when it isn't recognized. The first line is
    /// the error itself; the rest may be a log with unrelated words, so it is looked at second.
    public static func key(_ raw: String?) -> Key? {
        guard let raw, !raw.isEmpty else { return nil }
        let first = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        for text in [first, raw] {
            let t = text.lowercased()
            for rule in rules where rule.patterns.contains(where: { t.contains($0.lowercased()) }) {
                return rule.key
            }
        }
        return nil
    }

    /// The plain line for a raw error, in the current language.
    public static func text(_ raw: String?) -> String? {
        key(raw).map { L.t("errors.\($0.rawValue)") }
    }
}
