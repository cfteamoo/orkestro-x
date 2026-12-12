import Foundation

/// Settings → Appearance → Tabs → Colors: the tab strip and the active tab in the light theme.
/// The same colour is the background of the screens shown in a tab before and after a session
/// (connecting, "Session ended", Home). The dark theme has one look and does not read this.
public struct TabColors: Equatable, Sendable {
    /// The names of the sets, in the order of the list in Settings: the strips lightest first,
    /// then the compact size's own set, then the user's own colours. The greys were measured by
    /// the owner on his Mac (light theme).
    public static let sets = ["menu", "finder", "lightGrey", "macos", "finderCompact", "custom"]
    /// The set of a new file: the strip of macOS's own tab bars (measured in TextEdit), the look of 0.57.
    public static let defaultSet = "macos"
    public static let defaultStrip = "#E8E8E8"
    public static let defaultActive = "#FFFFFF"

    /// The strip's colour as "#RRGGBB".
    public var strip: String
    /// The active tab's colour as "#RRGGBB".
    public var active: String
    /// Compact size: the capsule that holds the tabs and its 0.5-pt border, as "#RRGGBB";
    /// nil = the strip's colour and the default border.
    public var bar: String?
    public var barBorder: String?

    public init(strip: String, active: String, bar: String? = nil, barBorder: String? = nil) {
        self.strip = strip
        self.active = active
        self.bar = bar
        self.barBorder = barBorder
    }

    /// The set that goes with a tab size (the owner's choice, 0.75): choosing "compact" picks
    /// Finder's compact colours, going back to "normal" picks "finder".
    public static func set(forSize size: String) -> String {
        size == "compact" ? "finderCompact" : "finder"
    }

    /// The sets offered under Colors in the normal size: all but the compact size's own (0.77;
    /// in the compact size the item is hidden and its set is always used).
    public static let normalSets = sets.filter { $0 != "finderCompact" }

    /// The set in use: the compact size always has its own; the normal size never has it (a
    /// file that chose it in 0.75 – 0.76 gets "finder", as going back to normal gives).
    public static func setName(in s: Settings) -> String {
        if s.string("tabSize") == "compact" { return "finderCompact" }
        let set = s.string("tabColors")
        return set == "finderCompact" ? "finder" : set
    }

    /// The colours in use (see `setName(in:)`).
    public static func current(_ s: Settings) -> TabColors {
        of(set: setName(in: s), customStrip: s.string("tabStripColor"), customActive: s.string("tabActiveColor"))
    }

    /// The colours of a set. `customStrip` and `customActive` are used by "custom" only; a
    /// value that is not "#RRGGBB" falls back to the default set's colour. An unknown set is
    /// the default one.
    public static func of(set: String, customStrip: String = "", customActive: String = "") -> TabColors {
        switch set {
        case "menu": return TabColors(strip: "#F7F7F7", active: defaultActive)
        case "finder": return TabColors(strip: "#F1F2F2", active: defaultActive)
        case "lightGrey": return TabColors(strip: "#EFEFEF", active: defaultActive)
        // Measured in Finder and TextEdit (macOS 26): a white row, the tabs in a #E8E8E8 capsule
        // with a #DCDCDC border, the active tab white.
        case "finderCompact": return TabColors(strip: "#FFFFFF", active: defaultActive, bar: "#E8E8E8", barBorder: "#DCDCDC")
        case "custom":
            return TabColors(strip: valid(customStrip) ?? defaultStrip, active: valid(customActive) ?? defaultActive)
        default: return TabColors(strip: defaultStrip, active: defaultActive)
        }
    }

    /// A set name saved by 0.72 → the set of 0.73. 0.72's "grey" is the same colour as "macos";
    /// its "system", "darkGrey" and "accent" are gone and become the default.
    public static func migrated(_ set: String) -> String {
        if sets.contains(set) { return set }
        return defaultSet
    }

    /// "#RRGGBB" in capitals, or nil.
    public static func valid(_ hex: String) -> String? {
        let s = hex.trimmingCharacters(in: .whitespaces).uppercased()
        guard s.count == 7, s.hasPrefix("#"), s.dropFirst().allSatisfy({ $0.isHexDigit }) else { return nil }
        return s
    }
}

extension Settings {
    /// Settings → Appearance → Tabs → Size (the owner's choices, 0.75 and 0.77). Compact: the
    /// rounded style and Finder's compact colours; the style chosen before is kept and comes
    /// back with the normal size, the colours come back as "finder".
    public mutating func setTabSize(_ size: String) {
        let was = string("tabSize")
        guard size != was else { return }
        if size == "compact" {
            set("tabStyleNormal", string("tabStyle"))
            set("tabStyle", "rounded")
        } else {
            let before = string("tabStyleNormal")
            if before == "square" || before == "rounded" { set("tabStyle", before) }
            set("tabStyleNormal", "")
        }
        set("tabSize", size)
        set("tabColors", TabColors.set(forSize: size))
    }
}
