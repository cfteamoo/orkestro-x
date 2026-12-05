import Foundation

/// How an RDP connection looks and behaves: its own overrides, else folders (graphics), else the
/// global settings. Same rules as Orkestro's src/shared/rdp.ts.
public struct RdpDisplay: Equatable, Sendable {
    public var hidpi: Bool
    /// Picture scale, % (50–200).
    public var zoom: Int
    /// "window" or "1920x1080" …
    public var resolution: String
    public var colorDepth: Int
    public var clipboard: Bool
    public var sound: String
    public var nla: Bool
    public var console: Bool
    /// The app checks the server certificate (off = accept any).
    public var certCheck: Bool

    public init(node: Node?, settings: Settings) {
        hidpi = node?.onOff("highDpi") ?? settings.bool("rdpHighDpi")
        zoom = min(200, max(50, node?.raw["zoom"]?.intValue ?? settings.int("rdpZoom")))
        resolution = node?.option("resolution") ?? settings.string("rdpResolution")
        let depth = node?.raw["colorDepth"]?.intValue ?? settings.int("rdpColorDepth")
        colorDepth = rdpColorDepths.contains(depth) ? depth : 32
        clipboard = node?.onOff("clipboard") ?? settings.bool("rdpClipboard")
        sound = node?.option("sound") ?? settings.string("rdpSound")
        nla = node?.onOff("nla") ?? settings.bool("rdpNla")
        console = node?.raw["console"]?.boolValue ?? false
        certCheck = node?.onOff("certCheck") ?? settings.bool("rdpCertCheck")
    }
}

public struct RdpGeometry: Equatable, Sendable {
    /// Remote desktop size in pixels.
    public var width: Int
    public var height: Int
    /// Remote pixels per point of the view (when the size follows the window).
    public var ratio: Double
    /// Windows scale, % (100–500), and the device scale sent with it.
    public var desktopScale: Int
    public var deviceScale: Int
    /// A fixed resolution, fitted into the window.
    public var fixed: Bool
}

public enum RdpConfig {
    /// Graphics mode: connection → folders up the tree → global.
    public static func gfx(_ nodes: [Node], id: String, settings: Settings) -> String {
        Tree.inherited(nodes, id: id, global: settings.string("rdpGfx")) { $0.option("gfx") }.value
    }

    /// Performance flags: per-connection "on"/"off" or the global value.
    public static func perf(_ node: Node, settings: Settings) -> [PerfKey: Bool] {
        var out: [PerfKey: Bool] = [:]
        for k in PerfKey.allCases {
            switch node.raw["perf"]?[k.rawValue]?.stringValue {
            case "on": out[k] = true
            case "off": out[k] = false
            default: out[k] = settings.perf(k)
            }
        }
        return out
    }

    /// What each Mac modifier sends: the connection's choice, else the global one.
    public static func mods(_ node: Node?, settings: Settings) -> [ModKey: ModTarget] {
        var out: [ModKey: ModTarget] = [:]
        for k in ModKey.allCases {
            out[k] = node?.raw["mods"]?[k.rawValue]?.stringValue.flatMap(ModTarget.init(rawValue:)) ?? settings.mod(k)
        }
        return out
    }

    /// Typing mode: "keys" (scancodes) or "chars" (Unicode in the Mac layout).
    public static func input(_ node: Node?, settings: Settings) -> RdpInputMode {
        node?.option("input").flatMap(RdpInputMode.init(rawValue:))
            ?? RdpInputMode(rawValue: settings.string("rdpInput")) ?? .keys
    }

    /// Device scale factor matching a desktop scale (MS-RDPBCGR allows 100, 140, 180).
    public static func deviceScale(for desktopScale: Int) -> Int {
        desktopScale >= 180 ? 180 : desktopScale >= 140 ? 140 : 100
    }

    /// Remote desktop size and Windows scale for a view of `width`×`height` points.
    ///
    /// One remote pixel per point normally, one per screen pixel with High DPI. The picture scale
    /// works through Windows scaling (sharp): Windows scale = zoom × pixels per point. Below 100 %
    /// Windows can't go, so the desktop gets more pixels instead (and is drawn smaller). Windows
    /// needs an even width; sizes are rounded up so the picture always covers the view.
    public static func geometry(width: Double, height: Double, backingScale: Double, display d: RdpDisplay) -> RdpGeometry {
        if d.resolution != "window" {
            let parts = d.resolution.split(separator: "x").compactMap { Int($0) }
            let w = parts.count == 2 ? parts[0] : 1920
            let h = parts.count == 2 ? parts[1] : 1080
            let ds = min(500, max(100, d.zoom))
            return RdpGeometry(width: w, height: h, ratio: 1, desktopScale: ds, deviceScale: deviceScale(for: ds), fixed: true)
        }
        let base = d.hidpi ? backingScale : 1
        let scale = min(5, max(1, Double(d.zoom) / 100 * base))
        let r = scale * 100 / Double(d.zoom)
        var w = Int((width * r - 0.001).rounded(.up))
        w += w & 1
        let h = Int((height * r - 0.001).rounded(.up))
        let ds = Int((scale * 100).rounded())
        return RdpGeometry(width: w, height: h, ratio: r, desktopScale: ds, deviceScale: deviceScale(for: ds), fixed: false)
    }

    /// The helper's options (ORK_RDP_OPTS).
    public static func helperOptions(gfx: String, perf: [PerfKey: Bool], geometry: RdpGeometry?, display: RdpDisplay?,
                                     retry: Bool) -> String {
        // gfx and sound come from the connections file as text: only the known values go into the
        // option string (anything else could add options of its own, or make the string too
        // long for the helper).
        let mode = GfxMode(rawValue: gfx)?.rawValue ?? GfxMode.auto.rawValue
        var parts = ["gfx=\(mode)"] + PerfKey.allCases.map { "\($0.rawValue)=\(perf[$0] == true ? 1 : 0)" }
        if let g = geometry, g.desktopScale > 100 { parts += ["dsf=\(g.desktopScale)", "devsf=\(g.deviceScale)"] }
        if let d = display {
            parts += ["bpp=\(d.colorDepth)", "clip=\(d.clipboard ? 1 : 0)", "snd=\(RdpSound(rawValue: d.sound)?.rawValue ?? RdpSound.local.rawValue)", "nla=\(d.nla ? 1 : 0)"]
            if d.console { parts.append("console=1") }
            if d.certCheck { parts.append("cert=1") }
        }
        if retry { parts.append("retry=1") }
        return parts.joined(separator: ";")
    }
}

/// Mac trackpad and wheel → whole RDP wheel notches.
public struct WheelAccumulator: Sendable {
    private var acc = 0.0
    /// Points of trackpad movement per notch (linear, no acceleration).
    public var pointsPerNotch: Double

    public init(pointsPerNotch: Double) { self.pointsPerNotch = pointsPerNotch }

    /// Points per notch for the "Scroll speed" setting.
    public static func points(_ speed: String) -> Double {
        switch speed {
        case "slow": return 60
        case "fast": return 15
        default: return 30
        }
    }

    /// delta: positive = content moves down/right. A notched wheel gives one notch per click; a
    /// trackpad's small deltas are summed, the remainder kept for the next event.
    public mutating func feed(_ delta: Double, discrete: Bool) -> Int {
        if discrete {
            acc = 0
            return delta == 0 ? 0 : (delta > 0 ? 1 : -1)
        }
        if acc != 0 && (delta > 0) != (acc > 0) { acc = 0 }
        acc += delta
        let n = Int(acc / pointsPerNotch)
        acc -= Double(n) * pointsPerNotch
        return n
    }
}
