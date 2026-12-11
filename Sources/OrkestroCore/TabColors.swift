import Foundation

/// Settings → Appearance → Tabs → Colors: the tab strip and the active tab in the light theme.
/// The same colour is the background of the screens shown in a tab before and after a session
/// (connecting, "Session ended", Home). The dark theme has one look and does not read this.
public struct TabColors: Equatable, Sendable {
    /// The names of the sets, lightest strip first, in the order of the list in Settings.
    /// The greys were measured by the owner on his Mac (light theme).
    public static let sets = ["menu", "finder", "lightGrey", "macos", "custom"]
    /// The set of a new file: the strip of macOS's own tab bars (measured in TextEdit), the look of 0.57.
    public static let defaultSet = "macos"
    public static let defaultStrip = "#E8E8E8"
    public static let defaultActive = "#FFFFFF"

    /// The strip's colour as "#RRGGBB".
    public var strip: String
    /// The active tab's colour as "#RRGGBB".
    public var active: String

    public init(strip: String, active: String) {
        self.strip = strip
        self.active = active
    }

    /// The colours of a set. `customStrip` and `customActive` are used by "custom" only; a
    /// value that is not "#RRGGBB" falls back to the default set's colour. An unknown set is
    /// the default one.
    public static func of(set: String, customStrip: String = "", customActive: String = "") -> TabColors {
        switch set {
        case "menu": return TabColors(strip: "#F7F7F7", active: defaultActive)
        case "finder": return TabColors(strip: "#F1F2F2", active: defaultActive)
        case "lightGrey": return TabColors(strip: "#EFEFEF", active: defaultActive)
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
