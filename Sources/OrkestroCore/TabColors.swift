import Foundation

/// Settings → Appearance → Tabs and Background: the tab bar's and the screens' colours in the
/// light theme (the dark theme has one look and does not read this). Three tab styles (0.80):
/// - "flat": tabs over the row's whole height; Tabs → Colors gives the row and the active tab;
/// - "square" and "rounded": a white row (as Finder's) with all tabs in one grey bar — small
///   corners or a capsule — the active tab a white shape inside it; Tabs → Colors gives the bar
///   (stored apart, so each style keeps its own choice, 0.81).
/// Background → Color gives the screens shown in a tab before and after a session (connecting,
/// "Session ended", Home, no tabs) — `page`, whatever the style (0.81).
public struct TabColors: Equatable, Sendable {
    /// The names of the sets, strips lightest first, then the user's own colours. The greys were
    /// measured by the owner on his Mac (light theme).
    public static let sets = ["menu", "finder", "lightGrey", "macos", "custom"]
    /// Colors of a new file: Finder's grey (the owner's choice, 0.80).
    public static let defaultSet = "finder"
    /// The bar's colour of a new file: the grey of macOS's own tabs (measured in Finder and TextEdit).
    public static let defaultCapsuleSet = "macos"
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
    /// The 0.5-pt border of the grey bar (Finder's).
    public static let barBorderColor = "#DCDCDC"

    /// The styles, in the order of the list in Settings.
    public static let styles = ["flat", "square", "rounded"]

    /// The row's colour as "#RRGGBB".
    public var strip: String
    /// The active tab's colour as "#RRGGBB".
    public var active: String
    /// Square and rounded styles: the grey bar holding the tabs and its border; nil = flat.
    public var bar: String?
    public var barBorder: String?
    /// The background of the screens in a tab (connecting, "Session ended", Home).
    public var page: String

    public init(strip: String, active: String, bar: String? = nil, barBorder: String? = nil, page: String? = nil) {
        self.strip = strip
        self.active = active
        self.bar = bar
        self.barBorder = barBorder
        self.page = page ?? strip
    }

    /// The tabs are in one grey bar (square or rounded style).
    public static func isBarStyle(_ style: String) -> Bool { style == "square" || style == "rounded" }

    /// The style in use ("flat" for anything unknown).
    public static func style(in s: Settings) -> String {
        let v = s.string("tabStyle")
        return styles.contains(v) ? v : "flat"
    }

    /// The Colors set in use (an unknown one is the default).
    public static func setName(in s: Settings) -> String { migrated(s.string("tabColors")) }

    /// The bar's set in use (square and rounded styles).
    public static func capsuleSetName(in s: Settings) -> String {
        let v = s.string("tabCapsuleColors")
        return sets.contains(v) ? v : defaultCapsuleSet
    }

    /// Background → Color: the set in use.
    public static func pageSetName(in s: Settings) -> String {
        let v = s.string("pageColors")
        return sets.contains(v) ? v : defaultPageSet
    }

    /// The settings key that Tabs → Colors edits for a style: the row's set for flat tabs, the
    /// bar's set for square and rounded.
    public static func colorsKey(forStyle style: String) -> String {
        isBarStyle(style) ? "tabCapsuleColors" : "tabColors"
    }

    /// The colours in use, for the style in use.
    public static func current(_ s: Settings) -> TabColors {
        let page = of(set: pageSetName(in: s), customStrip: s.string("pageColor")).strip
        guard isBarStyle(style(in: s)) else {
            let set = of(set: setName(in: s), customStrip: s.string("tabStripColor"), customActive: s.string("tabActiveColor"))
            return TabColors(strip: set.strip, active: set.active, page: page)
        }
        let bar = of(set: capsuleSetName(in: s), customStrip: s.string("tabCapsuleColor"), customActive: s.string("tabActiveColor"))
        return TabColors(strip: "#FFFFFF", active: bar.active, bar: bar.strip, barBorder: barBorderColor, page: page)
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
