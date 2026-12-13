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
    /// The names of the sets, strips lightest first (0.89: "White" first, no "Custom"). The greys
    /// were measured by the owner on his Mac (light theme); "lightGrey" is the window background
    /// of classic macOS, #ECECEC (0.89; #EFEFEF before, a grey of mine).
    public static let sets = ["white", "menu", "finder", "lightGrey", "macos"]
    /// Colors of a new file: the grey of macOS's tabs (the owner's choice, 0.89; Finder's before).
    public static let defaultSet = "macos"
    /// Square and rounded styles, light theme: the active tab's 1-pt outline (0.89: always this
    /// grey, the Outline item is gone).
    public static let activeOutline = "#C7C7CC"
    /// Background → Color of a new file: the menus' grey (the owner's choice, 0.89).
    public static let defaultPageSet = "menu"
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
        let page = of(set: pageSetName(in: s)).strip
        let set = of(set: setName(in: s))
        return TabColors(strip: set.strip, active: set.active, page: page)
    }

    /// The colours of a set; the active tab is white in all of them. An unknown set is the
    /// default one.
    public static func of(set: String) -> TabColors {
        switch set {
        case "white": return TabColors(strip: "#FFFFFF", active: defaultActive)
        case "menu": return TabColors(strip: "#F7F7F7", active: defaultActive)
        case "finder": return TabColors(strip: "#F1F2F2", active: defaultActive)
        case "lightGrey": return TabColors(strip: "#ECECEC", active: defaultActive)
        case "macos": return TabColors(strip: "#E8E8E8", active: defaultActive)
        default: return of(set: defaultSet)
        }
    }

    /// A set name saved by an earlier version → a set of now. 0.72's "grey" is the colour of
    /// "macos"; 0.75 – 0.79's "finderCompact" became Finder's grey; other gone sets ("custom"
    /// since 0.89) are the default.
    public static func migrated(_ set: String) -> String {
        if sets.contains(set) { return set }
        if set == "grey" { return "macos" }
        if set == "finderCompact" { return "finder" }
        return defaultSet
    }

    /// "#RRGGBB" in capitals, or nil.
    public static func valid(_ hex: String) -> String? {
        let s = hex.trimmingCharacters(in: .whitespaces).uppercased()
        guard s.count == 7, s.hasPrefix("#"), s.dropFirst().allSatisfy({ $0.isHexDigit }) else { return nil }
        return s
    }
}
