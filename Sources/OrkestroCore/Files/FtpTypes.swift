import Crypto
import Foundation

/// FTP connection failures, with texts for the tab.
public enum FtpError: Error, Equatable {
    /// The server never answered (timeout, no route) — worth one more try after a fresh VPN.
    case noAnswer
    case refused
    case resolve
    case authFailed
    case tls(String)
    case certRejected
    case other(String)

    public var message: String {
        switch self {
        case .noAnswer: return L.t("errors.timeout")
        case .refused: return L.t("errors.refused")
        case .resolve: return L.t("errors.dns")
        case .authFailed: return L.t("errors.auth")
        case .tls: return L.t("errors.tls")
        case .certRejected: return L.t("trust.declined")
        case .other(let s): return s
        }
    }

    public var noAnswer: Bool { self == .noAnswer }
}

/// A server certificate as the trust check needs it.
public struct TlsCertificate: Sendable, Equatable {
    /// DER of every certificate the server sent, the server's own first.
    public var chain: [Data]
    /// SHA-256 of the server's certificate, "AB:CD:…" (the same as Orkestro stores).
    public var fingerprint: String
    public var subject: String?
    public var issuer: String?

    public init(chain: [Data], subject: String? = nil, issuer: String? = nil) {
        self.chain = chain
        fingerprint = chain.first.map(Self.fingerprint) ?? ""
        self.subject = subject
        self.issuer = issuer
    }

    public static func fingerprint(_ der: Data) -> String {
        SHA256.hash(data: der).map { String(format: "%02X", $0) }.joined(separator: ":")
    }
}
