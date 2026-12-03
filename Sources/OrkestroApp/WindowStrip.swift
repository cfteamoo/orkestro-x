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
struct WindowStrip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let g = model.bar
        if model.phase == .ready {
            let sidebar = g.edge > g.x + 30
            // Up to the sidebar's edge; with the sidebar hidden, the icons' own width.
            let iconsZone = sidebar ? g.edge - g.x : model.iconRowNaturalWidth + 14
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
        nc.addObserver(self, selector: #selector(changed), name: NSSplitView.didResizeSubviewsNotification, object: nil)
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

    private func refresh() {
        guard let main, let own = window else { return }
        let x = convert(NSPoint.zero, to: nil).x
        // In full screen the title bar is in a window of its own; keep the last height there.
        let full = main.styleMask.contains(.fullScreen)
        let h = full ? frame.height : max(28, main.frame.height - main.contentLayoutRect.height)
        // To the window's right edge, less a little room for what is left of the toolbar.
        let w = max(200, (own.frame.width - x - 8).rounded(.down))
        if abs(frame.width - w) > 0.5 || abs(frame.height - h) > 0.5 { setFrameSize(NSSize(width: w, height: h)) }
        var edge: CGFloat = 0
        if let item = WindowAccessor.sidebarItem(in: main), !item.isCollapsed {
            let v = item.viewController.view
            edge = v.convert(NSPoint(x: v.bounds.maxX, y: 0), to: nil).x
        }
        let g = BarGeometry(x: x, width: w, height: h, edge: edge)
        let m = AppModel.shared
        let o = m.bar
        if abs(o.x - g.x) > 0.25 || abs(o.width - g.width) > 0.25 || abs(o.height - g.height) > 0.25 || abs(o.edge - g.edge) > 0.25 {
            m.bar = g
        }
        // The tabs' backgrounds reach the row's top and bottom (the tabs are 28 pt, centred);
        // the first tab starts right at the sidebar's edge.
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
        w.addTitlebarAccessoryViewController(c)
        controller = c
    }
}
#endif
