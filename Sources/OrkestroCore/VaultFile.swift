import Foundation

/// What is stored in a .orkestro file (Orkestro's format, schema 2).
public struct VaultFile: Equatable, Sendable {
    /// Argon2id parameters when a master password is set; nil = the key is in the key file.
    public var kdf: VaultCrypto.KdfParams?
    public var sentinel: Secret
    public var nodes: [Node]
    public var settings: Settings
    /// Remembered server certificates and keys (TrustEntry[] as JSON), encrypted.
    public var trust: Secret?
    /// Top-level fields this version doesn't know, written back unchanged.
    public var extra: [String: JSONValue]

    public init(kdf: VaultCrypto.KdfParams?, sentinel: Secret, nodes: [Node], settings: Settings,
                trust: Secret?, extra: [String: JSONValue] = [:]) {
        self.kdf = kdf
        self.sentinel = sentinel
        self.nodes = nodes
        self.settings = settings
        self.trust = trust
        self.extra = extra
    }
}

public enum VaultFormatError: Error, Equatable {
    case damagedJson
    case damagedObject
    case notOrkestro
    case noSchema
    case newerSchema(Int)
    case noSentinel

    public var message: String {
        switch self {
        case .damagedJson: return L.t("vault.damagedJson")
        case .damagedObject: return L.t("vault.damagedObject")
        case .notOrkestro: return L.t("vault.notOrkestro")
        case .noSchema: return L.t("vault.noSchema")
        case .newerSchema(let n): return L.t("vault.newerSchema", n)
        case .noSentinel: return L.t("vault.damagedObject")
        }
    }
}

extension VaultFile {
    static let knownKeys: Set<String> = ["app", "schema", "kdf", "sentinel", "nodes", "settings", "trust"]

    public static func parse(_ data: Data) throws -> VaultFile {
        let raw: JSONValue
        do { raw = try JSONValue.parse(data) } catch { throw VaultFormatError.damagedJson }
        guard let obj = raw.objectValue else { throw VaultFormatError.damagedObject }
        guard obj["app"]?.stringValue == "orkestro" else { throw VaultFormatError.notOrkestro }
        // A whole number that fits an Int (anything else in a damaged file is "no schema").
        guard let schema = obj["schema"]?.intValue, schema >= 0 else { throw VaultFormatError.noSchema }
        if schema > schemaVersion { throw VaultFormatError.newerSchema(schema) }
        guard let sentinel = Secret(json: obj["sentinel"]) else { throw VaultFormatError.noSentinel }

        let savedSettings = obj["settings"]?.objectValue ?? [:]
        var settings = Settings.merged(savedSettings)
        migrateSettings(&settings, saved: savedSettings)

        let globalHighDpi = settings.bool("rdpHighDpi")
        let nodes = (obj["nodes"]?.arrayValue ?? []).compactMap { v -> Node? in
            guard let o = v.objectValue, o["id"]?.stringValue != nil, o["kind"]?.stringValue != nil else { return nil }
            return migrateNode(Node(raw: o), globalHighDpi: globalHighDpi)
        }
        var extra: [String: JSONValue] = [:]
        for (k, v) in obj where !knownKeys.contains(k) { extra[k] = v }
        return VaultFile(
            kdf: VaultCrypto.KdfParams(json: obj["kdf"]), sentinel: sentinel, nodes: nodes, settings: settings,
            trust: Secret(json: obj["trust"]), extra: extra)
    }

    /// The same steps as Orkestro's migrate(), so a file from any Orkestro version opens the same way.
    static func migrateSettings(_ s: inout Settings, saved: [String: JSONValue]) {
        // Before 1.12: Windows scale (100/150/200) with High DPI on → picture scale = scale / 2.
        if saved["rdpZoom"] == nil, let scale = saved["rdpScale"]?.doubleValue, saved["rdpHighDpi"]?.boolValue == true {
            s.raw["rdpZoom"] = .number(scale / 2)
        }
        s.raw["rdpScale"] = nil
        // Before 1.10 the row height was "density": regular = 28 px.
        if saved["listRowHeight"] == nil, saved["density"]?.stringValue == "regular" {
            s.raw["listRowHeight"] = 28
        }
        // 1.19–1.20 had "⌘ → Control" for SSH (removed in 1.21).
        s.raw["sshCmdKey"] = nil
        // 0.42: uploading over a file of the same name asks first (it used to replace silently).
        // A file keeps every setting, changed by the user or not, so the old default can't be
        // told from a choice: every file saved before this change gets "ask" once. A choice
        // made after that stays.
        if (saved["defaultsVersion"]?.intValue ?? 0) < 1 {
            if saved["filesConflict"]?.stringValue == "replace" { s.set("filesConflict", "ask") }
            s.set("defaultsVersion", 1)
        }
        // 0.80: "square" became a new style (the tabs in one grey bar); what was saved as
        // "square" is the flat look, now called "flat" (the owner's choice). Once per file.
        if (saved["defaultsVersion"]?.intValue ?? 0) < 2 {
            if saved["tabStyle"]?.stringValue == "square" { s.set("tabStyle", "flat") }
            s.set("defaultsVersion", 2)
        }
        s.raw["tabStyleNormal"] = nil
        // 0.73 and 0.80: tab colour sets that no longer exist become today's (TabColors.migrated).
        if let set = saved["tabColors"]?.stringValue, TabColors.migrated(set) != set {
            s.set("tabColors", TabColors.migrated(set))
        }
        // Toolbars saved before the current version get the new buttons appended once.
        let savedVersion = saved["toolbarVersion"]?.intValue ?? 1
        if let savedToolbar = saved["toolbar"]?.arrayValue?.compactMap({ $0.stringValue }),
            savedVersion < Settings.toolbarVersion
        {
            var bar = savedToolbar
            for v in (savedVersion + 1)...Settings.toolbarVersion {
                for b in Settings.toolbarAdded[v] ?? [] where !bar.contains(b) { bar.append(b) }
            }
            s.toolbar = bar
            s.set("toolbarVersion", Settings.toolbarVersion)
        }
    }

    static func migrateNode(_ node: Node, globalHighDpi: Bool) -> Node {
        var n = node
        if n.kind == .ssh { n.raw["cmdKey"] = nil }
        if n.kind == .rdp, let scale = n.raw["scale"]?.doubleValue {
            n.raw["scale"] = nil
            let hidpi = n.onOff("highDpi") ?? globalHighDpi
            if hidpi && n.raw["zoom"] == nil { n.raw["zoom"] = .number(scale / 2) }
        }
        return n
    }

    public var json: JSONValue {
        var o = extra
        o["app"] = "orkestro"
        o["schema"] = .number(Double(schemaVersion))
        o["kdf"] = kdf?.json ?? .null
        o["sentinel"] = sentinel.json
        o["nodes"] = .array(nodes.map { $0.json })
        o["settings"] = settings.json
        o["trust"] = trust?.json ?? .null
        return .object(o)
    }

    public func serialized() -> Data { json.data(pretty: true) }
}
