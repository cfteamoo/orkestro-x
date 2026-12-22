import Foundation

/// Messages between the app and the network helper (SSH, SFTP, FTP in a process of their own,
/// one per tab). Framed as the RDP helper's: type (1 byte) + length (4 bytes, big-endian) +
/// payload. Control messages carry JSON, data messages raw bytes.
public enum NetMessage {
    // app → helper
    /// NetStart. Always the first message; the password travels here and nowhere else.
    public static let start: UInt8 = 1
    /// The answer to hostKey / certificate: 1 byte, 1 = go on.
    public static let trust: UInt8 = 2
    /// Typed bytes for the shell.
    public static let input: UInt8 = 3
    /// Terminal size: columns (2 bytes), rows (2 bytes).
    public static let resize: UInt8 = 4
    /// NetRequest: one file operation.
    public static let request: UInt8 = 5
    /// Stop the operation: its id (4 bytes).
    public static let cancel: UInt8 = 6
    /// The answer to `want`: id (4 bytes) + the bytes of the file; none at its end.
    public static let fileData: UInt8 = 7
    /// The file could not be read: id (4 bytes) + the text.
    public static let fileError: UInt8 = 8
    /// So many more bytes of the shell's output are on the screen (4 bytes).
    public static let shown: UInt8 = 9

    // helper → app
    /// NetHostKey (SSH, SFTP); an empty payload when the key could not be read.
    public static let hostKey: UInt8 = 20
    /// NetCertificate (FTPS with the certificate check on).
    public static let certificate: UInt8 = 21
    /// Connected and logged in.
    public static let ready: UInt8 = 22
    /// NetFailure: no connection. The helper ends after it.
    public static let failed: UInt8 = 23
    /// Bytes from the shell.
    public static let output: UInt8 = 24
    /// The shell ended or the connection was lost: the reason as text, may be empty.
    public static let closed: UInt8 = 25
    /// NetReply to a NetRequest.
    public static let reply: UInt8 = 26
    /// A piece of a download: id (4 bytes) + offset (8 bytes) + bytes.
    public static let chunk: UInt8 = 27
    /// An upload needs the next piece: id (4 bytes) + offset (8 bytes) + how many bytes (4 bytes).
    public static let want: UInt8 = 28
    /// Bytes moved so far: id (4 bytes) + count (8 bytes).
    public static let progress: UInt8 = 29

    public static func frame(_ type: UInt8, _ payload: Data = Data()) -> Data {
        var d = Data(capacity: 5 + payload.count)
        d.append(type)
        appendU32(&d, UInt32(payload.count))
        d.append(payload)
        return d
    }

    public static func json<T: Encodable>(_ type: UInt8, _ value: T) -> Data {
        frame(type, (try? JSONEncoder().encode(value)) ?? Data())
    }

    public static func decode<T: Decodable>(_ type: T.Type, _ payload: Data) -> T? {
        try? JSONDecoder().decode(type, from: payload)
    }

    public static func appendU32(_ d: inout Data, _ v: UInt32) {
        d.append(UInt8(truncatingIfNeeded: v >> 24))
        d.append(UInt8(truncatingIfNeeded: v >> 16))
        d.append(UInt8(truncatingIfNeeded: v >> 8))
        d.append(UInt8(truncatingIfNeeded: v))
    }

    public static func appendU64(_ d: inout Data, _ v: UInt64) {
        appendU32(&d, UInt32(truncatingIfNeeded: v >> 32))
        appendU32(&d, UInt32(truncatingIfNeeded: v))
    }

    /// Big-endian numbers out of a payload; nil when it is too short.
    public static func u32(_ b: [UInt8], _ at: Int) -> UInt32? {
        guard at >= 0, b.count >= at + 4 else { return nil }
        return UInt32(b[at]) << 24 | UInt32(b[at + 1]) << 16 | UInt32(b[at + 2]) << 8 | UInt32(b[at + 3])
    }

    public static func u64(_ b: [UInt8], _ at: Int) -> UInt64? {
        guard let hi = u32(b, at), let lo = u32(b, at + 4) else { return nil }
        return UInt64(hi) << 32 | UInt64(lo)
    }

    /// A message that starts with an operation's id.
    public static func withId(_ type: UInt8, _ id: UInt32, _ rest: Data = Data()) -> Data {
        var p = Data(capacity: 4 + rest.count)
        appendU32(&p, id)
        p.append(rest)
        return frame(type, p)
    }
}

public struct NetStart: Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case ssh, sftp, ftp }

    public var kind: Kind
    public var host: String
    public var port: Int
    public var user: String
    public var password: String
    /// Files: the folder opened first instead of the home folder.
    public var startDir: String?
    /// FTP: "none", "explicit" or "implicit".
    public var encryption: String?
    /// FTPS: show the certificate to the app before logging in.
    public var certCheck: Bool
    public var timeout: Double
    /// SSH: the size of the terminal.
    public var cols: Int
    public var rows: Int
    /// The language of error texts ("en", "ru").
    public var lang: String
    /// The helper shuts itself into a sandbox before it connects (NetSandbox); these folders
    /// (the app's connections and key) are closed to it wherever they lie. nil: no sandbox.
    public var hidden: [String]?

    public init(kind: Kind, host: String, port: Int, user: String, password: String, startDir: String? = nil,
                encryption: String? = nil, certCheck: Bool = false, timeout: Double = 15, cols: Int = 80, rows: Int = 24,
                lang: String = L.lang.rawValue, hidden: [String]? = nil) {
        self.kind = kind
        self.host = host
        self.port = port
        self.user = user
        self.password = password
        self.startDir = startDir
        self.encryption = encryption
        self.certCheck = certCheck
        self.timeout = timeout
        self.cols = cols
        self.rows = rows
        self.lang = lang
        self.hidden = hidden
    }
}

public struct NetHostKey: Codable, Sendable {
    public var type: String
    public var fingerprint: String

    public init(type: String, fingerprint: String) {
        self.type = type
        self.fingerprint = fingerprint
    }
}

public struct NetCertificate: Codable, Sendable {
    /// DER of every certificate, the server's own first.
    public var chain: [Data]
    public var subject: String?
    public var issuer: String?

    public init(chain: [Data], subject: String?, issuer: String?) {
        self.chain = chain
        self.subject = subject
        self.issuer = issuer
    }
}

/// Why there is no connection.
public struct NetFailure: Codable, Sendable, Error {
    public var message: String
    /// The server never answered: worth one more try after a fresh VPN.
    public var noAnswer: Bool
    /// "hostKeyRejected", "certRejected", "authFailed" or nil.
    public var code: String?

    public init(message: String, noAnswer: Bool = false, code: String? = nil) {
        self.message = message
        self.noAnswer = noAnswer
        self.code = code
    }

    public init(_ error: Error) {
        if let e = error as? NetFailure {
            self = e
        } else if let e = error as? SshError {
            self.init(message: e.message, noAnswer: e.noAnswer,
                      code: e == .hostKeyRejected ? "hostKeyRejected" : e == .authFailed ? "authFailed" : nil)
        } else if let e = error as? FtpError {
            self.init(message: e.message, noAnswer: e.noAnswer,
                      code: e == .certRejected ? "certRejected" : e == .authFailed ? "authFailed" : nil)
        } else {
            self.init(message: error.filesMessage)
        }
    }
}

public struct NetRequest: Codable, Sendable {
    public enum Op: String, Codable, Sendable { case home, list, stat, mkdir, rename, remove, chmod, download, upload }

    public var id: UInt32
    public var op: Op
    public var path: String
    /// rename: the new path.
    public var to: String?
    public var isDir: Bool?
    public var mode: UInt?
    /// upload: the length of the file.
    public var size: Int64?

    public init(id: UInt32, op: Op, path: String = "", to: String? = nil, isDir: Bool? = nil, mode: UInt? = nil, size: Int64? = nil) {
        self.id = id
        self.op = op
        self.path = path
        self.to = to
        self.isDir = isDir
        self.mode = mode
        self.size = size
    }
}

public struct NetEntry: Codable, Sendable {
    public var name: String
    public var kind: String
    public var linkTo: String?
    public var size: Int64
    /// Seconds since 1970.
    public var mtime: Double?
    public var perms: String?
    public var owner: String?

    public init(_ e: RemoteEntry) {
        name = e.name
        kind = e.kind.rawValue
        linkTo = e.linkTo?.rawValue
        size = e.size
        mtime = e.mtime?.timeIntervalSince1970
        perms = e.perms
        owner = e.owner
    }

    public var entry: RemoteEntry {
        RemoteEntry(name: name, kind: RemoteKind(rawValue: kind) ?? .file, linkTo: linkTo.flatMap(RemoteKind.init(rawValue:)),
                    size: size, mtime: mtime.map { Date(timeIntervalSince1970: $0) }, perms: perms, owner: owner)
    }
}

/// A FilesError across the process boundary. Other errors arrive as their text.
public struct NetError: Codable, Sendable {
    public var code: String
    public var text: String

    public init(_ error: Error) {
        let pair: (String, String)
        if let e = error as? FilesError {
            switch e {
            case .canceled: pair = ("canceled", "")
            case .notFound(let p): pair = ("notFound", p)
            case .denied(let p): pair = ("denied", p)
            case .exists(let p): pair = ("exists", p)
            case .notEmpty(let p): pair = ("notEmpty", p)
            case .noSpace: pair = ("noSpace", "")
            case .lost: pair = ("lost", "")
            case .local(let s): pair = ("local", s)
            case .refused(let p): pair = ("refused", p)
            case .server(let s): pair = ("server", s)
            }
        } else {
            pair = ("server", error.filesMessage)
        }
        code = pair.0
        text = pair.1
    }

    public var filesError: FilesError {
        switch code {
        case "canceled": return .canceled
        case "notFound": return .notFound(text)
        case "denied": return .denied(text)
        case "exists": return .exists(text)
        case "notEmpty": return .notEmpty(text)
        case "noSpace": return .noSpace
        case "lost": return .lost
        case "local": return .local(text)
        case "refused": return .refused(text)
        default: return .server(text)
        }
    }
}

public struct NetReply: Codable, Sendable {
    public var id: UInt32
    public var error: NetError?
    /// home: the folder.
    public var text: String?
    public var entries: [NetEntry]?
    /// stat: what the path is; nil when it doesn't exist.
    public var kind: String?
    /// Transfers: bytes moved in the end.
    public var bytes: Int64?

    public init(id: UInt32) { self.id = id }
}
