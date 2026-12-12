import Foundation

/// Settings → Appearance → Tabs and Background: the tab bar's and the screens' colours in the
/// light theme (the dark theme has one look and does not read this). Three tab styles (0.80):
/// - "flat": tabs over the row's whole height, the active one with a line on each side;
/// - "square" and "rounded": the active tab a shape 2 pt inside the row — small corners or a
///   capsule — with an outline (0.85; 0.80 – 0.84 had a grey bar holding the tabs).
/// Tabs → Colors gives the row and the active tab, the same for every style (0.85).
/// Background → Color gives the screens shown in a tab before and after a session (connecting,
/// "Session ended", Home, no tabs) — `page`, whatever the style (0.81).
public struct TabColors: Equatable, Sendable {
    /// The names of the sets, strips lightest first, then the user's own colours. The greys were
    /// measured by the owner on his Mac (light theme).
    public static let sets = ["menu", "finder", "lightGrey", "macos", "custom"]
    /// Colors of a new file: Finder's grey (the owner's choice, 0.80).
    public static let defaultSet = "finder"
    /// Square and rounded styles, light theme: the active tab's 1-pt outline. Settings →
    /// Appearance → Tabs → Outline, three of Apple's greys lighter than 0.82's #AEAEB2 (the
    /// owner's wish, 0.83).
    public static let outlines = ["step", "lighter", "lightest"]
    public static let defaultOutline = "lighter"
    public static func outlineName(in s: Settings) -> String {
        let v = s.string("tabOutline")
        return outlines.contains(v) ? v : defaultOutline
    }
    public static func outline(in s: Settings) -> String {
        switch outlineName(in: s) {
        case "step": return "#BCBCC0"
        case "lightest": return "#D1D1D6"
        default: return "#C7C7CC"
        }
    }
    /// Background → Color of a new file: Finder's grey (the owner's choice, 0.81).
    public static let defaultPageSet = "finder"
    public static let defaultStrip = "#E8E8E8"
    public static let defaultActive = "#FFFFFF"

    /// The styles, in the order of the list in Settings.
    public static let styles = ["flat", "square", "rounded"]

    /// The row's colour as "#RRGGBB".
    public var strip: String
    /// The active tab's colour as "#RRGGBB".
    public var active: String
    /// The background of the screens in a tab (connecting, "Session ended", Home).
    public var page: String

    public init(strip: String, active: String, page: String? = nil) {
        self.strip = strip
        self.active = active
        self.page = page ?? strip
    }

    /// The active tab is a shape inside the row (square or rounded style).
    public static func isBarStyle(_ style: String) -> Bool { style == "square" || style == "rounded" }

    /// The style in use ("flat" for anything unknown).
    public static func style(in s: Settings) -> String {
        let v = s.string("tabStyle")
        return styles.contains(v) ? v : "flat"
    }

    /// The Colors set in use (an unknown one is the default).
    public static func setName(in s: Settings) -> String { migrated(s.string("tabColors")) }

    /// Background → Color: the set in use.
    public static func pageSetName(in s: Settings) -> String {
        let v = s.string("pageColors")
        return sets.contains(v) ? v : defaultPageSet
    }

    /// The colours in use (the same for every style).
    public static func current(_ s: Settings) -> TabColors {
        let page = of(set: pageSetName(in: s), customStrip: s.string("pageColor")).strip
        let set = of(set: setName(in: s), customStrip: s.string("tabStripColor"), customActive: s.string("tabActiveColor"))
        return TabColors(strip: set.strip, active: set.active, page: page)
    }

    /// The colours of a set. `customStrip` and `customActive` are used by "custom" only; a
    /// value that is not "#RRGGBB" falls back to the default colours. An unknown set is the
    /// default one.
    public static func of(set: String, customStrip: String = "", customActive: String = "") -> TabColors {
        switch set {
        case "menu": return TabColors(strip: "#F7F7F7", active: defaultActive)
        case "finder": return TabColors(strip: "#F1F2F2", active: defaultActive)
        case "lightGrey": return TabColors(strip: "#EFEFEF", active: defaultActive)
        case "macos": return TabColors(strip: "#E8E8E8", active: defaultActive)
        case "custom":
            return TabColors(strip: valid(customStrip) ?? defaultStrip, active: valid(customActive) ?? defaultActive)
        default: return of(set: defaultSet)
        }
    }

    /// A set name saved by an earlier version → a set of now. 0.72's "grey" is the colour of
    /// "macos"; 0.75 – 0.79's "finderCompact" became Finder's grey; other gone sets are the default.
    public static func migrated(_ set: String) -> String {
        if sets.contains(set) { return set }
        if set == "grey" { return "macos" }
        return defaultSet
    }

    /// "#RRGGBB" in capitals, or nil.
    public static func valid(_ hex: String) -> String? {
        let s = hex.trimmingCharacters(in: .whitespaces).uppercased()
        guard s.count == 7, s.hasPrefix("#"), s.dropFirst().allSatisfy({ $0.isHexDigit }) else { return nil }
        return s
    }
}
