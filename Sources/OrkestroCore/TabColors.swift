import Foundation

/// Settings → Appearance → Tabs → Colours: the tab strip and the active tab in the light theme.
/// The dark theme has one look and does not read this.
public struct TabColors: Equatable, Sendable {
    /// The names of the sets, in the order of the list in Settings.
    public static let sets = ["system", "lightGrey", "grey", "darkGrey", "accent", "custom"]
    /// The set of a new file: the grey strip with a white active tab (the look of 0.57).
    public static let defaultSet = "grey"
    public static let defaultStrip = "#E8E8E8"
    public static let defaultActive = "#FFFFFF"

    /// The strip's colour as "#RRGGBB"; nil = the system's window colour.
    public var strip: String?
    /// The active tab's colour as "#RRGGBB"; nil = tinted with the accent colour.
    public var active: String?
    /// The accent line under the active square tab and the accent outline of the rounded one.
    public var accentMarks: Bool

    public init(strip: String?, active: String?, accentMarks: Bool) {
        self.strip = strip
        self.active = active
        self.accentMarks = accentMarks
    }

    /// The colours of a set. `customStrip` and `customActive` are used by "custom" only; a
    /// value that is not "#RRGGBB" falls back to the default set's colour. An unknown set is
    /// the default one.
    public static func of(set: String, customStrip: String = "", customActive: String = "") -> TabColors {
        switch set {
        case "system": return TabColors(strip: nil, active: "#E8E8E8", accentMarks: false)
        case "lightGrey": return TabColors(strip: "#EFEFEF", active: "#FFFFFF", accentMarks: false)
        case "darkGrey": return TabColors(strip: "#DDDDDD", active: "#FFFFFF", accentMarks: false)
        case "accent": return TabColors(strip: "#F2F2F4", active: nil, accentMarks: true)
        case "custom":
            return TabColors(strip: valid(customStrip) ?? defaultStrip, active: valid(customActive) ?? defaultActive,
                             accentMarks: false)
        default: return TabColors(strip: defaultStrip, active: defaultActive, accentMarks: false)
        }
    }

    /// "#RRGGBB" in capitals, or nil.
    public static func valid(_ hex: String) -> String? {
        let s = hex.trimmingCharacters(in: .whitespaces).uppercased()
        guard s.count == 7, s.hasPrefix("#"), s.dropFirst().allSatisfy({ $0.isHexDigit }) else { return nil }
        return s
    }
}
