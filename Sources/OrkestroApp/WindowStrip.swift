#if os(macOS)
import AppKit
import OrkestroCore
import SwiftUI

/// The toolbar icons and the tabs as one strip of our own across the window's title bar row, from
/// the window buttons to the right edge (a leading title bar accessory). Not checked on a Mac.
///
/// They were window toolbar items before, with widths we set from measurements. Those arrive a
/// frame after macOS has laid the toolbar out, so while the sidebar's edge moved quickly an item
/// was too wide for a frame and macOS hid it in », or moved it. The strip's width depends only on
/// the window's width, which a sidebar drag doesn't change, and inside it the layout is ours.
///
/// In the compact tab size (Settings → Appearance → Tabs → Size) the same strip is a row of our
/// own over the window's top (ReadyView) and the one in the title bar shows nothing: one strip
/// at a time, so the tabs' menu and frames belong to the one on screen.
struct WindowStrip: View {
    @Environment(AppModel.self) private var model
    /// In the title bar accessory (normal size) or in our own row (compact size).
    var inTitlebar = true

    var body: some View {
        let g = model.bar
        if inTitlebar == model.compactTabs {
            Color.clear.frame(width: 0, height: 0)
        } else if model.phase == .ready {
            // The sidebar's edge: from the split view itself, read as it moves; if that gave
            // nothing, the sidebar's own measurement (a frame later, which here only means the
            // tabs trail the edge a little).
            let edge = g.edge > 30 ? g.edge : (model.sidebarVisible ? (model.sidebarMaxX ?? 0) : 0)
            let sidebar = edge > g.x + 30
            // Up to the sidebar's edge; with the sidebar hidden, the icons' own width.
            let iconsZone = sidebar ? edge - g.x : model.iconRowNaturalWidth + 14
            HStack(spacing: 0) {
                SidebarToolbar(model: model, width: sidebar ? iconsZone - 14 : nil)
                    .padding(.leading, 6)
                    .frame(width: iconsZone, height: g.height, alignment: .leading)
                    .background(WindowDragArea())
                TabBarView(width: max(120, g.width - iconsZone))
            }
            .frame(width: g.width, height: g.height, alignment: .leading)
            .clipped()
        } else {
            WindowDragArea().frame(width: g.width, height: g.height)
        }
    }
}

/// Holds WindowStrip in the title bar and keeps its size and the sidebar's edge up to date, in the
/// same pass in which the window or the split view changes (no wait for a SwiftUI measurement).
final class StripView: NSView {
    private weak var main: NSWindow?
    /// The window's split view (sidebar | detail), taken from its own resize notification.
    private weak var split: NSSplitView? { didSet { Self.mainSplit = split } }
    /// The same, for SidebarEdgeReset.
    @MainActor static weak var mainSplit: NSSplitView?
    private let host: NSHostingView<AnyView>

    init(main: NSWindow) {
        self.main = main
        host = NSHostingView(rootView: AnyView(WindowStrip().environment(AppModel.shared)))
        let h = max(28, main.frame.height - main.contentLayoutRect.height)
        super.init(frame: NSRect(x: 0, y: 0, width: max(200, main.frame.width - 84), height: h))
        // Our frame decides the size, not the SwiftUI content; no title bar safe area inside.
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(changed), name: NSWindow.didResizeNotification, object: main)
        nc.addObserver(self, selector: #selector(changed), name: NSWindow.didEnterFullScreenNotification, object: main)
        nc.addObserver(self, selector: #selector(changed), name: NSWindow.didExitFullScreenNotification, object: main)
        nc.addObserver(self, selector: #selector(changed), name: NSWindow.didUpdateNotification, object: main)
        nc.addObserver(self, selector: #selector(splitChanged(_:)), name: NSSplitView.didResizeSubviewsNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        refresh()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refresh()
    }

    @objc private func changed() { refresh() }

    @objc private func splitChanged(_ n: Notification) {
        if let sv = n.object as? NSSplitView, isMainSplit(sv) {
            split = sv
            // Only a width the user set is kept: the divider dragged (the notification names it,
            // or the mouse button is down and it is not the window being resized). The widths
            // the sidebar passes through at launch, on closing and with the window's size are not.
            let dragged = n.userInfo?["NSSplitViewDividerIndex"] != nil
                || (NSEvent.pressedMouseButtons & 1 == 1 && main?.inLiveResize == false)
            if dragged, widthApplied, let first = sv.arrangedSubviews.first ?? sv.subviews.first, !sv.isSubviewCollapsed(first) {
                saveWidth(first.frame.width)
            }
        }
        refresh()
    }

    private var widthApplied = false
    private var widthSave: DispatchWorkItem?

    private func saveWidth(_ w: CGFloat) {
        let width = Int(w.rounded())
        guard width >= 220 else { return }
        widthSave?.cancel()
        let item = DispatchWorkItem {
            MainActor.assumeIsolated {
                if AppModel.shared.settings.int("sidebarWidth") != width {
                    AppModel.shared.updateSettings { $0.set("sidebarWidth", width) }
                }
            }
        }
        widthSave = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    /// Once, when the split view is first there: the sidebar gets the saved width outright (the
    /// "ideal width" SwiftUI passes on is only a wish, and the sidebar came up narrow).
    private func applySavedWidth() {
        guard !widthApplied, let sv = split, let first = sv.arrangedSubviews.first ?? sv.subviews.first,
              !sv.isSubviewCollapsed(first), first.frame.width >= 1 else { return }
        widthApplied = true
        let want = CGFloat(min(520, max(220, AppModel.shared.settings.int("sidebarWidth"))))
        DispatchQueue.main.async { [weak sv] in
            guard let sv, let first = sv.arrangedSubviews.first ?? sv.subviews.first else { return }
            if abs(first.frame.width - want) > 1 { sv.setPosition(want, ofDividerAt: 0) }
        }
    }

    /// The side-by-side split view that spans the window (not one inside a tab).
    private func isMainSplit(_ sv: NSSplitView) -> Bool {
        guard let main, sv.window === main, sv.isVertical, sv.subviews.count >= 2 else { return false }
        return sv.frame.width >= main.frame.width - 4
    }

    private func findSplit(in v: NSView, depth: Int = 0) -> NSSplitView? {
        if let sv = v as? NSSplitView, isMainSplit(sv) { return sv }
        guard depth < 12 else { return nil }
        for c in v.subviews { if let f = findSplit(in: c, depth: depth + 1) { return f } }
        return nil
    }

    /// The sidebar's right edge in the window; 0 if it can't be told from the split view.
    private func splitEdge() -> CGFloat {
        guard let main else { return 0 }
        if split == nil, let root = main.contentView { split = findSplit(in: root) }
        guard let sv = split, let first = (sv.arrangedSubviews.first ?? sv.subviews.first) else { return 0 }
        if first.isHidden || sv.isSubviewCollapsed(first) || first.frame.width < 1 { return 0 }
        let x = first.convert(NSPoint(x: first.bounds.maxX, y: 0), to: nil).x
        // Only a real sidebar: not wider than most of the window.
        return x < main.frame.width - 100 ? x : 0
    }

    private func refresh() {
        guard let main else { return }
        let m = AppModel.shared
        if m.compactTabs {
            refreshCompact(main)
            return
        }
        guard let own = window else { return }
        let x = convert(NSPoint.zero, to: nil).x
        // In full screen the title bar is in a window of its own; keep the last height there.
        let full = main.styleMask.contains(.fullScreen)
        let h = full ? frame.height : max(28, main.frame.height - main.contentLayoutRect.height)
        // To the window's right edge, less a little room for what is left of the toolbar.
        let w = max(200, (own.frame.width - x - 8).rounded(.down))
        if abs(frame.width - w) > 0.5 || abs(frame.height - h) > 0.5 { setFrameSize(NSSize(width: w, height: h)) }
        let edge = splitEdge()
        applySavedWidth()
        let g = BarGeometry(x: x, width: w, height: h, edge: edge)
        let o = m.bar
        if abs(o.x - g.x) > 0.25 || abs(o.width - g.width) > 0.25 || abs(o.height - g.height) > 0.25 || abs(o.edge - g.edge) > 0.25 {
            m.bar = g
        }
        setExtent(h)
    }

    /// The compact tab size: our own row across the window's top, from the window buttons to
    /// the right edge, `compactRow` high (or the title bar's height, if that is more). The
    /// buttons stay where macOS puts them.
    private func refreshCompact(_ main: NSWindow) {
        let m = AppModel.shared
        let full = main.styleMask.contains(.fullScreen)
        let title = full ? 0 : max(0, main.frame.height - main.contentLayoutRect.height)
        let h = max(AppModel.compactRow, title)
        var x: CGFloat = 8
        if !full, let b = main.standardWindowButton(.zoomButton), b.superview != nil {
            x = (b.convert(b.bounds, to: nil).maxX + 8).rounded()
        }
        let w = max(200, (main.frame.width - x).rounded(.down))
        let edge = splitEdge()
        applySavedWidth()
        let g = BarGeometry(x: x, width: w, height: h, edge: edge)
        let o = m.bar
        if abs(o.x - g.x) > 0.25 || abs(o.width - g.width) > 0.25 || abs(o.height - g.height) > 0.25 || abs(o.edge - g.edge) > 0.25 {
            m.bar = g
        }
        if abs(m.titlebarHeight - title) > 0.25 { m.titlebarHeight = title }
        setExtent(h)
    }

    /// The tabs' backgrounds reach the row's top and bottom (the tabs are 28 pt, centred);
    /// the first tab starts right at the sidebar's edge.
    private func setExtent(_ h: CGFloat) {
        let m = AppModel.shared
        let ext = max(0, (h - TabBarView.height) / 2)
        if abs(m.strip.extTop - ext) > 0.25 || abs(m.strip.extBottom - ext) > 0.25 || m.strip.extLeft != 0 {
            m.strip.extTop = ext
            m.strip.extBottom = ext
            m.strip.extLeft = 0
        }
    }
}

@MainActor
enum StripAccessory {
    private static var controller: NSTitlebarAccessoryViewController?

    static func install(in w: NSWindow) {
        guard controller == nil else { return }
        let c = NSTitlebarAccessoryViewController()
        c.layoutAttribute = .leading
        c.view = StripView(main: w)
        c.isHidden = AppModel.shared.compactTabs
        w.addTitlebarAccessoryViewController(c)
        controller = c
    }

    /// Hidden in the compact tab size: our own row is there instead (it would lie over it and
    /// take its clicks).
    static func setHidden(_ hidden: Bool) {
        if let c = controller, c.isHidden != hidden { c.isHidden = hidden }
    }
}

/// Keeps macOS from collapsing the sidebar by itself.
@MainActor
enum SidebarKeeper {
    /// The split view collapses inline sidebars automatically below
    /// `minimumThicknessForInlineSidebars`; 0 turns that off. Safe to call again and again (the
    /// split view may not exist yet at the first call).
    static func apply() {
        guard let sv = StripView.mainSplit, let c = sv.delegate as? NSSplitViewController else { return }
        if c.minimumThicknessForInlineSidebars != 0 { c.minimumThicknessForInlineSidebars = 0 }
    }
}

/// A double click on the sidebar's edge brings its width back to the default, 280 pt (as in
/// Orkestro). Works only if the window's split view was found (StripView). Not checked on a Mac.
@MainActor
enum SidebarEdgeReset {
    private static var monitor: Any?

    static func install(in w: NSWindow) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak w] e in
            guard e.clickCount == 2, let w, e.window === w else { return e }
            return MainActor.assumeIsolated { () -> NSEvent? in
                guard let sv = StripView.mainSplit, let first = sv.arrangedSubviews.first ?? sv.subviews.first,
                      !sv.isSubviewCollapsed(first) else { return e }
                let edge = first.convert(NSPoint(x: first.bounds.maxX, y: 0), to: nil).x
                let p = e.locationInWindow
                // On the divider, below the title bar row.
                guard abs(p.x - edge) <= 4, p.y < w.contentLayoutRect.maxY else { return e }
                sv.setPosition(280, ofDividerAt: 0)
                AppModel.shared.updateSettings { $0.set("sidebarWidth", 280) }
                // The divider has gone from under the pointer: the cursor is worked out again now,
                // not at the next mouse move (it stayed the resize arrows).
                w.invalidateCursorRects(for: sv)
                NSCursor.arrow.set()
                return nil
            }
        }
    }
}
#endif
