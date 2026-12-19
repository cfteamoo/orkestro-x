import Foundation

// Orkestro data model. The file format is Orkestro's (schema 2): a JSON object with nodes and
// settings. Nodes and settings are kept as JSON objects with typed accessors, so fields this
// version doesn't know are written back unchanged.

public enum NodeKind: String, CaseIterable, Sendable {
    case folder, rdp, ssh, ftp

    /// Order of kinds when the tree is sorted A–Z: folders first.
    public var rank: Int {
        switch self {
        case .folder: return 0
        case .rdp: return 1
        case .ssh: return 2
        case .ftp: return 3
        }
    }
}

/// Encrypted field (AES-256-GCM): base64 ciphertext, 12-byte nonce, 16-byte tag.
public struct Secret: Equatable, Sendable {
    public var ct: String
    public var iv: String
    public var tag: String

    public init(ct: String, iv: String, tag: String) {
        self.ct = ct
        self.iv = iv
        self.tag = tag
    }

    public init?(json: JSONValue?) {
        guard let o = json?.objectValue, let ct = o["ct"]?.stringValue, let iv = o["iv"]?.stringValue,
            let tag = o["tag"]?.stringValue
        else { return nil }
        self.init(ct: ct, iv: iv, tag: tag)
    }

    public var json: JSONValue { .object(["ct": .string(ct), "iv": .string(iv), "tag": .string(tag)]) }
}

public enum GfxMode: String, CaseIterable, Sendable { case auto, noh264, classic }
public enum PerfKey: String, CaseIterable, Sendable { case font, comp, themes, wallpaper, menuanim, fulldrag }
public enum ModKey: String, CaseIterable, Sendable { case shift, ctrl, alt, cmd }
public enum ModTarget: String, CaseIterable, Sendable { case shift, ctrl, alt, win, none }
public enum VpnMode: String, CaseIterable, Sendable { case folder, none, custom }
public enum ScrollSpeed: String, CaseIterable, Sendable { case slow, normal, fast }
public enum RdpResolution: String, CaseIterable, Sendable {
    case window
    case r1280x720 = "1280x720"
    case r1366x768 = "1366x768"
    case r1600x900 = "1600x900"
    case r1920x1080 = "1920x1080"
    case r2560x1440 = "2560x1440"
}
public enum RdpSound: String, CaseIterable, Sendable { case local, remote, off }
public enum RdpInputMode: String, CaseIterable, Sendable { case keys, chars }
public enum TermTheme: String, CaseIterable, Sendable { case app, dark, light }
public enum FtpEncryption: String, CaseIterable, Sendable {
    case sftp, explicit, implicit, none

    public var defaultPort: Int {
        switch self {
        case .sftp: return 22
        case .implicit: return 990
        case .explicit, .none: return 21
        }
    }
}

public let rdpColorDepths = [32, 24, 16, 15]
public let rdpZooms = [50, 75, 90, 100, 110, 125, 150, 175, 200]

/// One entry of the tree: a folder or a connection.
public struct Node: Identifiable, Equatable, Sendable {
    public var raw: [String: JSONValue]

    public init(raw: [String: JSONValue]) { self.raw = raw }

    public init(id: String = Node.newId(), kind: NodeKind, name: String, parentId: String?, order: Int) {
        raw = [
            "id": .string(id), "kind": .string(kind.rawValue), "name": .string(name),
            "parentId": parentId.map { .string($0) } ?? .null, "order": .number(Double(order))
        ]
        switch kind {
        case .folder:
            break
        case .rdp:
            raw["host"] = ""; raw["port"] = 3389; raw["username"] = ""; raw["domain"] = ""; raw["password"] = .null
        case .ssh:
            raw["host"] = ""; raw["port"] = 22; raw["username"] = ""; raw["password"] = .null
        case .ftp:
            raw["host"] = ""; raw["port"] = 21; raw["username"] = ""; raw["password"] = .null
            raw["encryption"] = "explicit"
        }
    }

    public static func newId() -> String { UUID().uuidString.lowercased() }

    public subscript(key: String) -> JSONValue? {
        get { raw[key] }
        set { raw[key] = newValue }
    }

    // MARK: Common fields

    public var id: String {
        get { raw["id"]?.stringValue ?? "" }
        set { raw["id"] = .string(newValue) }
    }
    public var kind: NodeKind { NodeKind(rawValue: raw["kind"]?.stringValue ?? "") ?? .folder }
    public var isFolder: Bool { kind == .folder }
    public var name: String {
        get { raw["name"]?.stringValue ?? "" }
        set { raw["name"] = .string(newValue) }
    }
    public var parentId: String? {
        get { raw["parentId"]?.stringValue }
        set { raw["parentId"] = newValue.map { .string($0) } ?? .null }
    }
    public var order: Int {
        // A damaged or hostile file can hold any number here: kept within a range where
        // "the next position" (max + 1) can't overflow.
        get { Swift.max(-1_000_000_000, Swift.min(1_000_000_000, raw["order"]?.doubleValue?.safeInt ?? 0)) }
        set { raw["order"] = .number(Double(newValue)) }
    }

    // MARK: Folder

    public var collapsed: Bool {
        get { raw["collapsed"]?.boolValue ?? false }
        set { raw["collapsed"] = .bool(newValue) }
    }

    // MARK: Connection

    public var host: String {
        get { raw["host"]?.stringValue ?? "" }
        set { raw["host"] = .string(newValue) }
    }
    public var port: Int {
        get { raw["port"]?.intValue ?? defaultPort }
        set { raw["port"] = .number(Double(newValue)) }
    }
    public var username: String {
        get { raw["username"]?.stringValue ?? "" }
        set { raw["username"] = .string(newValue) }
    }
    public var domain: String {
        get { raw["domain"]?.stringValue ?? "" }
        set { raw["domain"] = .string(newValue) }
    }
    public var password: Secret? {
        get { Secret(json: raw["password"]) }
        set { raw["password"] = newValue?.json ?? .null }
    }
    public var hasPassword: Bool { password != nil }

    /// VPN: folders keep it in `vpn`; connections have `vpnMode` + `vpn`.
    public var vpn: String? {
        get { raw["vpn"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } }
        set { raw["vpn"] = newValue.map { .string($0) } ?? Optional<JSONValue>.none }
    }
    public var vpnMode: VpnMode {
        get { VpnMode(rawValue: raw["vpnMode"]?.stringValue ?? "") ?? .folder }
        set { raw["vpnMode"] = .string(newValue.rawValue) }
    }
    /// A folder inside another one that goes without VPN whatever the folders above say
    /// (`vpnMode` "none" on the folder). A folder with nothing chosen follows the folder above.
    public var folderWithoutVpn: Bool {
        get { isFolder && raw["vpnMode"]?.stringValue == VpnMode.none.rawValue }
        set {
            if newValue { raw["vpnMode"] = .string(VpnMode.none.rawValue) } else { raw["vpnMode"] = nil }
        }
    }

    public var encryption: FtpEncryption {
        get { FtpEncryption(rawValue: raw["encryption"]?.stringValue ?? "") ?? .explicit }
        set { raw["encryption"] = .string(newValue.rawValue) }
    }
    public var startDir: String {
        get { raw["startDir"]?.stringValue ?? "" }
        set { raw["startDir"] = newValue.isEmpty ? Optional<JSONValue>.none : .string(newValue) }
    }

    /// The address to copy ("Copy Address" in the tree's menu): the address alone while the port
    /// is the usual one of this kind of connection, else "address:port"; an IPv6 address with a
    /// port goes in brackets ("[2001:db8::5]:3390"), or the port could not be told from it.
    public var addressToCopy: String {
        let address = host.trimmingCharacters(in: .whitespaces)
        guard !address.isEmpty, !isFolder, port != defaultPort else { return address }
        let bracketed = address.contains(":") && !address.hasPrefix("[")
        return (bracketed ? "[\(address)]" : address) + ":\(port)"
    }

    public var defaultPort: Int {
        switch kind {
        case .rdp: return 3389
        case .ssh: return 22
        case .ftp: return encryption.defaultPort
        case .folder: return 0
        }
    }

    /// An 'on' / 'off' override, or nil when the connection follows the global setting.
    public func onOff(_ key: String) -> Bool? {
        switch raw[key]?.stringValue {
        case "on": return true
        case "off": return false
        default: return nil
        }
    }

    public mutating func setOnOff(_ key: String, _ value: Bool?) {
        raw[key] = value.map { .string($0 ? "on" : "off") } ?? nil
    }

    /// A string-valued option; nil when missing or 'default'.
    public func option(_ key: String) -> String? {
        guard let s = raw[key]?.stringValue, s != "default" else { return nil }
        return s
    }

    public mutating func setOption(_ key: String, _ value: String?) {
        raw[key] = value.map { .string($0) } ?? nil
    }

    public var json: JSONValue { .object(raw) }
}

/// A server whose certificate (TLS) or key (SSH) the user accepted for good.
public struct TrustEntry: Equatable, Sendable {
    public enum Kind: String, Sendable { case tls, ssh }
    public var kind: Kind
    public var host: String
    public var port: Int
    public var fingerprint: String
    public var keyType: String?
    public var subject: String?
    public var issuer: String?
    public var validTo: String?
    public var savedAt: String

    public init(kind: Kind, host: String, port: Int, fingerprint: String, keyType: String? = nil,
                subject: String? = nil, issuer: String? = nil, validTo: String? = nil, savedAt: String) {
        self.kind = kind
        self.host = host
        self.port = port
        self.fingerprint = fingerprint
        self.keyType = keyType
        self.subject = subject
        self.issuer = issuer
        self.validTo = validTo
        self.savedAt = savedAt
    }

    public init?(json: JSONValue) {
        guard let k = json["kind"]?.stringValue.flatMap(Kind.init(rawValue:)), let host = json["host"]?.stringValue,
            let port = json["port"]?.intValue, let fp = json["fingerprint"]?.stringValue
        else { return nil }
        self.init(kind: k, host: host, port: port, fingerprint: fp, keyType: json["keyType"]?.stringValue,
                  subject: json["subject"]?.stringValue, issuer: json["issuer"]?.stringValue,
                  validTo: json["validTo"]?.stringValue, savedAt: json["savedAt"]?.stringValue ?? "")
    }

    public var json: JSONValue {
        var o: [String: JSONValue] = [
            "kind": .string(kind.rawValue), "host": .string(host), "port": .number(Double(port)),
            "fingerprint": .string(fingerprint), "savedAt": .string(savedAt)
        ]
        if let keyType { o["keyType"] = .string(keyType) }
        if let subject { o["subject"] = .string(subject) }
        if let issuer { o["issuer"] = .string(issuer) }
        if let validTo { o["validTo"] = .string(validTo) }
        return .object(o)
    }
}

/// File schema version (same as Orkestro 1.19+).
public let schemaVersion = 2
