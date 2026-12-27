import Foundation

/// App settings: Orkestro's settings object (same keys, same defaults) with typed accessors.
/// Unknown keys are kept and written back.
public struct Settings: Equatable, Sendable {
    public var raw: [String: JSONValue]

    /// Orkestro 1.23 DEFAULT_SETTINGS, key for key. New settings default to how things worked before.
    public static let defaults: [String: JSONValue] = [
        "language": "en",
        "theme": "system",
        // Settings → Appearance → Icons → Color: blue (0.89; the system colour before).
        "iconColor": 0,
        "iconCustomColor": "",
        "iconWeight": "regular",
        "sort": "az",
        "density": "compact",
        "contrast": "high",
        "listFontSize": 13,
        "listFontWeight": "regular",
        // Orkestro's letter spacing of the tree; no longer shown or used (0.74), kept so the file
        // stays the same for Orkestro.
        "listLetterSpacing": "normal",
        "listRowHeight": 24,
        "listTextRendering": "macos",
        "listIconSize": 18,
        "iconColorMode": "single",
        "typeColors": ["folder": 0, "rdp": 4, "ssh": 6, "ftp": 1],
        "typeCustomColors": ["folder": "", "rdp": "", "ssh": "", "ftp": ""],
        "rdpRenderer": "metal",
        "toolbarSize": "small",
        "toolbarLabels": false,
        // The owner's set (0.89): Settings, Collapse All, Edit, Copy Username, Copy Password.
        "toolbar": ["settings", "collapse", "properties", "copy-user", "copy-pass"],
        "toolbarVersion": 3,
        "sidebarWidth": 280,
        "tabCompanyMode": "same",
        // Settings → Appearance → Tabs → Style: "flat" (tabs over the row's height), "square" or
        // "rounded" — named Flat, Cards and Capsules (0.89). Before 0.80 "square" was the flat look.
        "tabStyle": "flat",
        "tabColors": "macos",
        // Settings → Appearance → Tabs → Size: "normal" (the toolbar row of macOS, 40 pt) or
        // "compact" (no toolbar: a plain title bar's row). Only the row's height changes.
        "tabSize": "compact",
        // Settings → Appearance → Background → Color: the screens in a tab (Home, connecting,
        // "Session ended", no tabs). A set of the tabs' colours.
        "pageColors": "menu",
        "tabCompanyWidth": "medium",
        "tabCompanyPlain": true,
        "showHome": true,
        "filesDownloadMode": "downloads",
        "filesDownloadDir": "",
        "filesConflict": "ask",
        "defaultsVersion": 2,
        "filesDoubleClick": "auto",
        "filesEditor": "",
        "filesShowHidden": false,
        "filesParallel": 1,
        "ftpDefaultProtocol": "explicit",
        "terminalTheme": "app",
        "sshFontSize": 13,
        "sshScrollback": 10000,
        "sshOptionMeta": false,
        "sshHostKeyCheck": false,
        "ftpsCertCheck": false,
        "rdpGfx": "auto",
        "rdpPerf": ["font": true, "comp": true, "themes": true, "wallpaper": true, "menuanim": true, "fulldrag": true],
        "rdpMods": ["shift": "shift", "ctrl": "ctrl", "alt": "alt", "cmd": "ctrl"],
        "rdpHighDpi": false,
        "rdpZoom": 100,
        "rdpResolution": "window",
        "rdpColorDepth": 32,
        "rdpClipboard": true,
        "rdpSound": "local",
        "rdpNla": true,
        "rdpCertCheck": false,
        "rdpInput": "keys",
        "scrollSpeed": "normal",
        "vpnDisconnectAfterLast": true,
        "vpnDisconnectOnQuit": true,
        "vpnShowInTabBar": true,
        "vpnSwitchOthers": true,
        "vpnAskSwitch": true,
        "checkUpdates": true,
        "betaUpdates": false,
        "backupEnabled": true,
        "backupFrequency": "daily",
        "backupKeep": 7,
        // The backup folder chosen in Settings (a full path); empty: the standard one.
        "backupFolder": "",
        "masterPassword": false,
        // This Mac keeps a copy of the password's key, so the password is not asked at a start.
        "rememberMaster": true,
        // Settings → Order: rows of the tree can't be dragged (against a slip of the mouse).
        "treeDragLock": false,
        // Settings → Icons: a double click on a row's icon opens its properties (off: the icon is
        // as the name, a double click connects).
        "iconOpensProperties": true,
        // Settings → General → Documentation: "Open Documentation" in a connection's menu, and
        // the folders (full paths) its notes file is looked for in.
        "docsEnabled": false,
        "docsFolders": [],
        // The file types looked in ("txt, md"); empty: every text file.
        "docsTypes": "txt, md",
        // Orkestro only — Settings → Notifications. Defaults as things worked before, except
        // RDP copy cards for any size (the owner's choice).
        "notifyRdpCards": "any",
        "notifyFileCards": "mb",
        "notifyDone": true,
        "notifyDock": true,
        "rdpAutoDownloadMb": 10
    ]

    /// Toolbar buttons added in each toolbar version (appended once to older toolbars).
    public static let toolbarAdded: [Int: [String]] = [2: ["properties", "copy-user", "copy-pass"], 3: ["collapse"]]
    public static let toolbarVersion = 3
    public static let allToolbarButtons = [
        "new-rdp", "new-ssh", "new-ftp", "new-folder", "properties", "copy-user", "copy-pass", "delete", "sort",
        "settings", "collapse"
    ]

    public init(raw: [String: JSONValue] = Settings.defaults) { self.raw = raw }

    /// Saved settings over the defaults; nested maps are merged key by key.
    public static func merged(_ saved: [String: JSONValue]) -> Settings {
        var out = defaults
        for (k, v) in saved { out[k] = v }
        for key in ["rdpPerf", "rdpMods", "typeColors", "typeCustomColors"] {
            var m = defaults[key]?.objectValue ?? [:]
            for (k, v) in saved[key]?.objectValue ?? [:] { m[k] = v }
            out[key] = .object(m)
        }
        return Settings(raw: out)
    }

    public subscript(key: String) -> JSONValue? {
        get { raw[key] ?? Settings.defaults[key] }
        set { raw[key] = newValue }
    }

    public func string(_ key: String) -> String { self[key]?.stringValue ?? Settings.defaults[key]?.stringValue ?? "" }
    /// Kept within ±2 000 000 000: the file can hold any number, and sizes are added to these.
    public func int(_ key: String) -> Int {
        let v = self[key]?.intValue ?? Settings.defaults[key]?.intValue ?? 0
        return Swift.max(-2_000_000_000, Swift.min(2_000_000_000, v))
    }
    public func bool(_ key: String) -> Bool { self[key]?.boolValue ?? Settings.defaults[key]?.boolValue ?? false }
    public mutating func set(_ key: String, _ v: String) { raw[key] = .string(v) }
    public mutating func set(_ key: String, _ v: Int) { raw[key] = .number(Double(v)) }
    public mutating func set(_ key: String, _ v: Bool) { raw[key] = .bool(v) }

    public func enumValue<E: RawRepresentable>(_ key: String, _ fallback: E) -> E where E.RawValue == String {
        E(rawValue: string(key)) ?? fallback
    }

    // MARK: Frequently used

    public var language: Lang {
        get { Lang(rawValue: string("language")) ?? .en }
        set { set("language", newValue.rawValue) }
    }
    public var sortManual: Bool { string("sort") == "manual" }
    /// Servers and folders can't be dragged in the tree.
    public var treeDragLock: Bool { bool("treeDragLock") }
    /// "Open Documentation" is in the connections' menu.
    public var docsEnabled: Bool { bool("docsEnabled") }
    /// The folders the notes files are looked for in: full paths, each once, none empty.
    public var docsFolders: [String] {
        get { (self["docsFolders"]?.arrayValue ?? []).compactMap { $0.stringValue }.filter { !$0.isEmpty } }
        set {
            var seen = Set<String>()
            raw["docsFolders"] = .array(newValue.filter { !$0.isEmpty && seen.insert($0).inserted }.map { .string($0) })
        }
    }
    /// The file types "Open Documentation" looks in; none: every text file.
    public var docsTypes: [String] { DocSearch.types(string("docsTypes")) }
    public var masterPassword: Bool {
        get { bool("masterPassword") }
        set { set("masterPassword", newValue) }
    }
    public var rememberMaster: Bool {
        get { bool("rememberMaster") }
        set { set("rememberMaster", newValue) }
    }
    public var toolbar: [String] {
        get { (self["toolbar"]?.arrayValue ?? []).compactMap { $0.stringValue } }
        set { raw["toolbar"] = .array(newValue.map { .string($0) }) }
    }

    public func perf(_ k: PerfKey) -> Bool { self["rdpPerf"]?[k.rawValue]?.boolValue ?? true }
    public func mod(_ k: ModKey) -> ModTarget {
        ModTarget(rawValue: self["rdpMods"]?[k.rawValue]?.stringValue ?? "") ?? (k == .cmd ? .ctrl : ModTarget(rawValue: k.rawValue)!)
    }
    public func typeColor(_ k: NodeKind) -> Int { self["typeColors"]?[k.rawValue]?.intValue ?? 0 }
    public func typeCustomColor(_ k: NodeKind) -> String { self["typeCustomColors"]?[k.rawValue]?.stringValue ?? "" }

    public mutating func setNested(_ key: String, _ sub: String, _ value: JSONValue) {
        var m = self[key]?.objectValue ?? [:]
        m[sub] = value
        raw[key] = .object(m)
    }

    /// After a restore: the places on this Mac — the documentation folders, the download folder,
    /// the editor — stay as `mine` has them; the file's may be another computer's. Where nothing
    /// is chosen here (a new Mac, a new file) the file's own are taken, as far as they `exist`.
    mutating func keepPlaces(of mine: Settings, exists: (String) -> Bool) {
        if mine.docsFolders.isEmpty {
            docsFolders = docsFolders.filter(exists)
        } else {
            docsFolders = mine.docsFolders
            set("docsEnabled", mine.docsEnabled)
        }
        if !mine.string("filesDownloadDir").isEmpty {
            set("filesDownloadDir", mine.string("filesDownloadDir"))
            set("filesDownloadMode", mine.string("filesDownloadMode"))
        } else if !string("filesDownloadDir").isEmpty, !exists(string("filesDownloadDir")) {
            set("filesDownloadDir", "")
            if string("filesDownloadMode") == "custom" { set("filesDownloadMode", "downloads") }
        }
        if !mine.string("filesEditor").isEmpty {
            set("filesEditor", mine.string("filesEditor"))
        } else if !string("filesEditor").isEmpty, !exists(string("filesEditor")) {
            set("filesEditor", "")
        }
    }

    public var json: JSONValue { .object(raw) }
}
