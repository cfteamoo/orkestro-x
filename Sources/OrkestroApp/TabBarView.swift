#if os(macOS)
import AppKit
import OrkestroCore
import SwiftUI

/// Tabs in the window toolbar (an item of the detail column, as Safari's tabs): Home, then a tab
/// per session; free space moves the window; the VPN indicator at the right end. The toolbar
/// handles clicks on them and centres them, whatever the tabs show. Tabs are reordered with a drag
/// of their own; Esc cancels. Not checked on a Mac.
struct TabBarView: View {
    @Environment(AppModel.self) private var model
    /// The width the toolbar gives the strip (from the detail column's width).
    let width: CGFloat
    /// The tab being dragged and how far it has moved.
    @State private var dragId: String?
    @State private var dragDX: CGFloat = 0
    @State private var dragX: CGFloat = 0
    @State private var frames: [String: CGRect] = [:]
    @State private var escMonitor: Any?

    private var shown: [TabItem] {
        model.tabs.filter { $0.kind != .home || model.settings.bool("showHome") }
    }

    /// Where the dragged tab would go: before this tab, or nil for the end.
    private var target: String? {
        guard let id = dragId else { return nil }
        for t in shown where t.id != id && t.kind != .home {
            if let f = frames[t.id], f.midX > dragX { return t.id }
        }
        return nil
    }

    /// A toolbar item's height (the tabs are 26).
    static let height: CGFloat = 28
    /// The VPN indicator's own width; the tabs get exactly the rest of the strip.
    @State private var vpnWidth: CGFloat = 0
    /// Behind the strip: right clicks on tabs are found against it.
    @State private var anchor = MenuAnchor.Box()

    private var tabsWidth: CGFloat { max(40, width - vpnWidth - 4) }

    var body: some View {
        HStack(spacing: 4) {
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    HStack(spacing: 0) {
                        ForEach(shown) { tab in
                            TabChip(tab: tab, dragging: dragId == tab.id, insertBefore: dragId != nil && target == tab.id,
                                    onDrag: { v in dragChanged(tab, v) }, onDragEnd: { dragEnded() })
                                // Before the offset: a dragged tab's background goes with it.
                                .anchorPreference(key: TabAnchorsKey.self, value: .bounds) { [tab.id: $0] }
                                .offset(x: dragId == tab.id ? dragDX : 0)
                                .zIndex(dragId == tab.id ? 1 : 0)
                                .background(GeometryReader { g in
                                    Color.clear
                                        .preference(key: TabFramesKey.self, value: [tab.id: g.frame(in: .named("tabs"))])
                                        .preference(key: StripFramesKey.self, value: [tab.id: g.frame(in: .named("strip"))])
                                })
                        }
                        if dragId != nil && target == nil {
                            Capsule().fill(Color.accentColor).frame(width: 2, height: 20)
                        }
                    }
                    // Compact size: the tabs start inside the capsule, as far from its edge as
                    // the capsule is from the row's top.
                    .padding(.leading, model.compactTabs ? TabBackgrounds.compactBar(row: model.bar.height).gap : 0)
                    // Tabs never shrink: a stack offers its flexible children equal shares, and
                    // tabs that could truncate took just half the strip and squeezed into it.
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(height: Self.height)
                    .coordinateSpace(name: "tabs")
                    .onPreferenceChange(TabFramesKey.self) { frames = $0 }
                    // The empty space after the last tab moves the window. It lives inside the
                    // scrolled content (the scroll view takes clicks over its whole area).
                    WindowDragArea()
                        .frame(minWidth: 20, maxWidth: .infinity)
                }
                // At least as wide as the visible strip, so the free space reaches the indicator.
                .frame(minWidth: tabsWidth, alignment: .leading)
                .frame(height: Self.height)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .vertical)
            .scrollIndicators(.never)
            // An explicit width (the strip minus the indicator): nothing left to negotiate.
            .frame(width: tabsWidth, height: Self.height, alignment: .leading)
            // Behind the scroll view, not in it (it would clip them to its own height).
            .backgroundPreferenceValue(TabAnchorsKey.self) { anchors in TabBackgrounds(anchors: anchors) }
            // Inside the same toolbar item: as an item of its own, its changing width made
            // macOS re-lay the toolbar and now and then hide it in ».
            // The wrapper is always there, so its width goes back to 0 with the indicator.
            HStack(spacing: 0) { VpnIndicator() }
                .fixedSize()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { vpnWidth = $0 }
        }
        .frame(width: width, height: Self.height)
        .coordinateSpace(name: "strip")
        .background(MenuAnchor(box: anchor))
        .onPreferenceChange(StripFramesKey.self) { f in TabMenuMonitor.shared.frames = f }
        .onAppear { TabMenuMonitor.shared.install(anchor: anchor) }
    }

    private func dragChanged(_ tab: TabItem, _ v: DragGesture.Value) {
        if dragId == nil {
            dragId = tab.id
            model.select(tab: tab.id)
            // Esc puts the tab back.
            escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
                guard e.keyCode == 53 else { return e }
                MainActor.assumeIsolated { cancelDrag() }
                return nil
            }
        }
        guard dragId == tab.id else { return }
        dragDX = v.translation.width
        dragX = v.location.x
    }

    private func dragEnded() {
        guard let id = dragId else { return }
        model.moveTab(id, before: target)
        cancelDrag()
    }

    private func cancelDrag() {
        dragId = nil
        dragDX = 0
        if let m = escMonitor { NSEvent.removeMonitor(m) }
        escMonitor = nil
    }
}

/// "Connecting": a blue arc going round.
struct TabSpinner: View {
    var body: some View {
        TimelineView(.animation) { t in
            Circle()
                .trim(from: 0.1, to: 0.8)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.75, lineCap: .round))
                .frame(width: 12, height: 12)
                .rotationEffect(.degrees(t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360))
        }
    }
}

struct TabAnchorsKey: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

/// The tabs' backgrounds (the owner's choice of flat tabs, variant A): the active tab's tint and
/// underline, the hover tint and hairlines between tabs, over the toolbar row's whole height.
/// Drawn in the tabs' own toolbar item, past its edges: for macOS the item keeps its height, so
/// the row doesn't grow. Laid out with the tabs themselves, so nothing trails them while the
/// sidebar's edge moves. If macOS clips a toolbar item to its bounds, they are 28 pt tall.
struct TabBackgrounds: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let anchors: [String: Anchor<CGRect>]
    static let companyFont: CGFloat = 9.5
    /// The rounded style: a tab is a capsule over the row's height, less this much above and
    /// below it.
    static let capsuleInset: CGFloat = 2
    /// Compact size: the capsule that holds the tabs is 28 pt as Finder's, less where the row is
    /// lower (macOS decides the row: a plain title bar), and as far from the row's left edge as
    /// from its top and bottom; the active tab sits 2 pt inside it.
    static func compactBar(row: CGFloat) -> (gap: CGFloat, height: CGFloat) {
        let h = max(18, min(TabBarView.height, row - 4))
        return (max(0, (row - h) / 2), h)
    }
    static let compactActiveInset: CGFloat = 2

    var body: some View {
        let g = model.strip
        let left = g.extLeft
        let active = model.activeTabId
        let hover = g.hoverId
        // Settings → Appearance → Tabs → Style: flat rectangles (the default) or capsules.
        let rounded = model.settings.string("tabStyle") == "rounded"
        // Light theme: the active tab has the colour of the set chosen in Settings → Appearance →
        // Tabs → Colors, with a 1-pt line on each side (square) or an outline in the same colour
        // (rounded). The dark theme keeps the grey active tab of 0.56 (the owner's choice, 9.12).
        let dark = scheme == .dark
        let activeFill = dark ? DialogColors.tabSelected : Color(hex: model.tabColors.active) ?? .white
        let side = DialogColors.tabActiveSide(model.tabColors)
        // Settings → Appearance → Tabs → Size → Compact: all tabs in one capsule, the active one
        // a smaller capsule inside it, short lines between the others (Finder, TextEdit). Square
        // style: the same with small corners.
        let compact = model.compactTabs
        let barFill = DialogColors.compactBar(model.tabColors)
        let barBorder = DialogColors.compactBarBorder(model.tabColors)
        // The company labels (the owner's choice: a small label in the top right corner, the
        // name stays in the middle). Drawn here because the tabs' scroll view is 28 pt tall and
        // clips what is above it.
        var labels: [String: (text: String, width: CGFloat?, dim: Bool)] = [:]
        for t in model.tabs {
            if let c = model.tabCompany(t) {
                let st = Sessions.shared.status(t.id)
                labels[t.id] = (c.text, c.width, st == .closed || st == .error)
            }
        }
        return GeometryReader { proxy in
            let order = anchors.map { ($0.key, proxy[$0.value]) }.sorted { $0.1.minX < $1.1.minX }
            Canvas { ctx, size in
                // The scroll view's visible part, in this view (which reaches past it on the left).
                let lo = left, hi = size.width
                // Compact: from the first tab to the end of the last one (the owner's wish, 0.76),
                // not further than the strip.
                let cb = Self.compactBar(row: size.height)
                let barEnd = min(hi - cb.gap, order.last.map { $0.1.maxX } ?? lo)
                let bar = CGRect(x: lo + cb.gap, y: (size.height - cb.height) / 2,
                                 width: max(0, barEnd - lo - cb.gap), height: cb.height)
                let barRadius: CGFloat = rounded ? bar.height / 2 : 6
                if compact && bar.width > 0 {
                    ctx.fill(Path(roundedRect: bar, cornerRadius: barRadius), with: .color(barFill))
                    ctx.stroke(Path(roundedRect: bar.insetBy(dx: 0.25, dy: 0.25), cornerRadius: barRadius - 0.25),
                               with: .color(barBorder), lineWidth: 0.5)
                }
                for (i, (id, f)) in order.enumerated() {
                    var x0 = max(f.minX, lo)
                    let x1 = min(f.maxX, hi)
                    // The first tab, not scrolled away: from the column's own edge.
                    if i == 0 && abs(f.minX - lo) < 1 { x0 = 0 }
                    guard x1 > x0 else { continue }
                    let next = i + 1 < order.count ? order[i + 1].0 : nil
                    if compact {
                        var c = ctx
                        c.clip(to: Path(roundedRect: bar, cornerRadius: barRadius))
                        let inset = Self.compactActiveInset
                        let shape = CGRect(x: f.minX + inset, y: bar.minY + inset,
                                           width: max(0, f.width - 2 * inset), height: bar.height - 2 * inset)
                        let r: CGFloat = rounded ? shape.height / 2 : 5
                        if id == active {
                            c.fill(Path(roundedRect: shape, cornerRadius: r), with: .color(activeFill))
                        } else if id == hover {
                            c.fill(Path(roundedRect: shape, cornerRadius: r), with: .color(Color.primary.opacity(0.06)))
                        }
                        // Between two plain tabs only: none after the last tab, none next to
                        // the active tab or the one under the pointer.
                        if id != active, id != hover, let next, next != active, next != hover {
                            let lineH = min(16, bar.height - 8)
                            c.fill(Path(CGRect(x: f.maxX - 0.5, y: size.height / 2 - lineH / 2, width: 1, height: lineH)),
                                   with: .color(DialogColors.compactSeparator))
                        }
                    } else if rounded {
                        // A capsule in the middle of the row's height, cut only where the strip
                        // ends (a tab scrolled halfway out keeps its round end inside).
                        var c = ctx
                        c.clip(to: Path(CGRect(x: lo, y: 0, width: max(0, hi - lo), height: size.height)))
                        // Almost the whole height of the row, whatever that is.
                        let h = max(20, size.height - 2 * Self.capsuleInset)
                        let shape = CGRect(x: f.minX + 1, y: (size.height - h) / 2, width: max(0, f.width - 2), height: h)
                        if id == active {
                            c.fill(Path(roundedRect: shape, cornerRadius: h / 2), with: .color(activeFill))
                            c.stroke(Path(roundedRect: shape.insetBy(dx: 0.5, dy: 0.5), cornerRadius: (h - 1) / 2),
                                     with: .color(dark ? DialogColors.tabSelectedOutline : side), lineWidth: 1)
                        } else if id == hover {
                            c.fill(Path(roundedRect: shape, cornerRadius: h / 2), with: .color(Color.primary.opacity(0.07)))
                        }
                        // A short line after a plain tab, the last one too; none next to the
                        // active tab or the one under the pointer.
                        if id != active, id != hover, next == nil || (next != active && next != hover) {
                            c.fill(Path(CGRect(x: f.maxX - 0.5, y: size.height / 2 - 7, width: 1, height: 14)), with: .color(DialogColors.tabBorder))
                        }
                    } else {
                        let r = CGRect(x: x0, y: 0, width: x1 - x0, height: size.height)
                        if id == active {
                            ctx.fill(Path(r), with: .color(activeFill))
                            if !dark {
                                // The sides only where they are the tab's own (not cut by the
                                // strip's edge when the tab is scrolled halfway out). No left
                                // side on the first tab at the column's edge: the sidebar's
                                // border is there already, two lines read as one thick one (0.74).
                                if f.minX >= lo - 0.5 && r.minX > 0.5 {
                                    ctx.fill(Path(CGRect(x: r.minX, y: 0, width: 1, height: r.height)), with: .color(side))
                                }
                                if f.maxX <= hi + 0.5 {
                                    ctx.fill(Path(CGRect(x: r.maxX - 1, y: 0, width: 1, height: r.height)), with: .color(side))
                                }
                            }
                        } else if id == hover {
                            ctx.fill(Path(r), with: .color(Color.primary.opacity(0.06)))
                        }
                        // A hairline after the tab, over the whole height; none on either side
                        // of the active tab.
                        let nextActive = next != nil && next == active
                        if id != active && !nextActive && f.maxX > lo && f.maxX <= hi {
                            ctx.fill(Path(CGRect(x: f.maxX - 0.5, y: 0, width: 0.5, height: size.height)), with: .color(DialogColors.tabBorder))
                        }
                    }
                    // Compact size: the company is after the name (TabChip), not in the corner.
                    if !compact, let label = labels[id] {
                        // In a capsule the label keeps clear of the round end.
                        let side: CGFloat = rounded || compact ? 12 : 7
                        let room = min(label.width ?? .greatestFiniteMagnitude, f.width - 2 * side)
                        func resolved(_ t: String) -> GraphicsContext.ResolvedText {
                            ctx.resolve(Text(t).font(.system(size: Self.companyFont)).foregroundStyle(Color.secondary))
                        }
                        // Cut at the end with "…" until it fits.
                        var text = label.text
                        var r = resolved(text)
                        var base = Substring(label.text)
                        while r.measure(in: CGSize(width: 4000, height: 40)).width > room, base.count > 1 {
                            base = base.dropLast()
                            text = base.trimmingCharacters(in: .whitespaces) + "…"
                            r = resolved(text)
                        }
                        var c = ctx
                        c.clip(to: Path(CGRect(x: lo, y: 0, width: max(0, hi - lo), height: size.height)))
                        c.opacity = label.dim ? 0.5 : 1
                        c.draw(r, at: CGPoint(x: f.maxX - side, y: compact ? bar.minY + 1.5 : rounded ? 2.5 : 1.5), anchor: .topTrailing)
                    }
                }
            }
        }
        .padding(.top, -g.extTop)
        .padding(.bottom, -g.extBottom)
        .padding(.leading, -left)
        .allowsHitTesting(false)
    }
}

struct TabFramesKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// A tab's content; its shape is drawn by TabBackgrounds in one of two styles (Settings →
/// Appearance → Tabs → Style). Square, the default: the strip's full height with a hairline on
/// the right. Rounded: a capsule almost as tall as the row. Light theme: the strip and
/// the active tab take the colours of the set chosen under Colors (TabColors); the active tab has
/// a thin line on each side, or an outline when rounded. Dark theme: the
/// active tab is a lighter grey and the other tabs' names a bit dimmer. The active tab's name is
/// a bit bolder; a closed session is dimmed. On hover the close button takes the icon's place.
struct TabChip: View {
    @Environment(AppModel.self) private var model
    let tab: TabItem
    var dragging = false
    var insertBefore = false
    var onDrag: (DragGesture.Value) -> Void = { _ in }
    var onDragEnd: () -> Void = {}
    @State private var hover = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let active = model.activeTabId == tab.id
        let status = Sessions.shared.status(tab.id)
        // Ended, with an error or without: grey icon, dimmed tab (the owner's choice).
        let closed = (status == .closed || status == .error) && tab.kind != .home
        let company = model.tabCompany(tab)
        // Compact size: Finder's tabs — smaller type, the names of the other tabs grey.
        let compact = model.compactTabs
        let iconSize: CGFloat = compact ? 11 : 13
        HStack(spacing: 6) {
            ZStack {
                if tab.kind != .home && hover {
                    Button { model.close(tab: tab.id) } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                            .frame(width: 16, height: 16)
                            .background(RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.08)))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L.t("tabs.close"))
                } else if tab.kind == .home {
                    icon.font(.system(size: iconSize))
                } else if status == .connecting {
                    TabSpinner()
                } else if status == .ready {
                    // Connected: the label colour, as before 0.37; the active tab's icon has the
                    // tree's icon colour (the owner's choice, 4.12).
                    icon.font(.system(size: iconSize))
                        .foregroundStyle(active ? treeIconColor(model.settings, tab.kind == .rdp ? .rdp : tab.kind == .ssh ? .ssh : .ftp)
                                         : compact ? Color.secondary : Color.primary)
                } else {
                    icon.font(.system(size: iconSize)).foregroundStyle(Color.secondary)
                }
            }
            .frame(width: 16, height: 16)
            // The name in the middle. The company (the connection's folder) is a small label in
            // the tab's top right corner, drawn by TabBackgrounds above the 28 pt of the tab; here
            // it only makes a short tab wide enough for it (the label spans the icon's side too).
            // Compact size: no room above the name in a 32-pt row, so the company follows it in
            // grey, "Terminal Admin · Acme" (the owner's variant A, 0.77).
            if compact, let company {
                HStack(spacing: 0) {
                    Text(tab.title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(1)
                    Text(" · " + company.text)
                        .fontWeight(.regular)
                        .foregroundStyle(Color.secondary.opacity(0.75))
                        .lineLimit(1)
                        .frame(maxWidth: company.width.map { $0 + 12 }, alignment: .leading)
                }
            } else {
                ZStack {
                    if let company {
                        Text(company.text)
                            .font(.system(size: TabBackgrounds.companyFont))
                            .lineLimit(1)
                            .frame(maxWidth: company.width)
                            .padding(.horizontal, -16)
                            .frame(height: 1)
                            .hidden()
                    }
                    Text(tab.kind == .home ? L.t("tabs.home") : tab.title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .font(.system(size: compact ? 11 : 12, weight: active ? .medium : .regular))
        // Always the system's label colour (#242424 here, light in the dark theme), whatever the
        // tree's text contrast (the owner's choice, 4.12). In the dark theme the tabs that are
        // not the active one are a little dimmer; in the light one they read badly that way.
        // Compact size: the other tabs' names are grey, as Finder's.
        .foregroundStyle(compact && !active ? Color.secondary : Color.primary.opacity(active || scheme == .light ? 1 : 0.78))
        .padding(.horizontal, compact ? 10 : 12)
        .frame(height: TabBarView.height)
        .frame(maxWidth: 260)
        // The shape and the separators are TabBackgrounds': over the whole toolbar row, past
        // the toolbar item's edges.
        .overlay(alignment: .leading) {
            if insertBefore { Capsule().fill(Color.accentColor).frame(width: 2).padding(.vertical, 3) }
        }
        .opacity(closed ? 0.5 : dragging ? 0.8 : 1)
        .contentShape(Rectangle())
        .onHover { h in
            hover = h
            if h { model.strip.hoverId = tab.id } else if model.strip.hoverId == tab.id { model.strip.hoverId = nil }
        }
        .onTapGesture { model.select(tab: tab.id) }
        // Home stays first: it can't be dragged.
        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("tabs"))
                    .onChanged { onDrag($0) }
                    .onEnded { _ in onDragEnd() },
                 including: tab.kind == .home ? .subviews : .all)
        // Right-click: TabMenuMonitor (the window toolbar takes right clicks on its items).
        .help(tab.kind == .home ? L.t("tabs.home") : tab.title)
    }

    @ViewBuilder private var icon: some View {
        switch tab.kind {
        case .home: Image(systemName: "house")
        case .ssh: outline("apple.terminal")
        case .rdp: outline("display")
        case .files: outline("externaldrive.connected.to.line.below")
        }
    }

    /// Outline only, in one colour, as the tree draws it (macOS would tint the monitor's screen).
    private func outline(_ name: String) -> some View {
        Image(systemName: name).symbolVariant(.none).symbolRenderingMode(.monochrome)
    }
}

extension AppModel {
    /// The company label of a tab: the folder its connection is in, and how wide it may be.
    func tabCompany(_ tab: TabItem) -> (text: String, width: CGFloat?)? {
        let s = settings
        let mode = s.string("tabCompanyMode")
        guard mode != "never", tab.kind != .home, let nid = tab.nodeId,
              let pid = node(nid)?.parentId, let folder = node(pid) else { return nil }
        // By default only where it tells tabs apart: another open tab has the same name and
        // comes from another folder (on every tab the labels read as clutter — the owner, 4.12).
        if mode != "always" {
            let twin = tabs.contains { o in
                guard o.id != tab.id, o.kind != .home, let on = o.nodeId,
                      o.title.caseInsensitiveCompare(tab.title) == .orderedSame else { return false }
                return node(on)?.parentId != pid
            }
            if !twin { return nil }
        }
        let text = s.bool("tabCompanyPlain") ? Tree.plainName(folder.name) : folder.name
        guard !text.isEmpty else { return nil }
        let width: CGFloat?
        switch s.string("tabCompanyWidth") {
        case "short": width = 60
        case "long": width = 140
        case "full": width = nil
        default: width = 90
        }
        return (text, width)
    }
}

/// Tab frames in the strip's own coordinates, for right clicks.
struct StripFramesKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Right clicks (and Control-clicks) on tabs, caught for the whole app before the window sees
/// them: the window toolbar, where the tabs live, takes right clicks on its items for its own
/// menu, so neither SwiftUI's context menu nor a view of ours over the tab ever got them. A click
/// that falls on a tab shows that tab's menu; any other click goes on untouched.
@MainActor
final class TabMenuMonitor {
    static let shared = TabMenuMonitor()
    var frames: [String: CGRect] = [:]
    private var anchor: MenuAnchor.Box?
    private var monitor: Any?

    func install(anchor: MenuAnchor.Box) {
        self.anchor = anchor
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { event in
            MainActor.assumeIsolated { TabMenuMonitor.shared.handle(event) }
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        let right = event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        guard right, let v = anchor?.view, let w = v.window, event.window === w else { return event }
        let p = v.convert(event.locationInWindow, from: nil)
        guard v.bounds.contains(p) else { return event }
        // The frames are top-down (SwiftUI); the anchor view may count from the bottom.
        let point = CGPoint(x: p.x, y: v.isFlipped ? p.y : v.bounds.height - p.y)
        guard let id = frames.first(where: { $0.value.contains(point) })?.key,
              let tab = AppModel.shared.tabs.first(where: { $0.id == id }), tab.kind != .home else { return event }
        NSMenu.popUpContextMenu(TabMenuBuilder.menu(for: tab), with: event, for: v)
        return nil
    }
}

/// The tab's menu (right click; doesn't switch to the tab), in Orkestro's order.
@MainActor
enum TabMenuBuilder {
    static func menu(for tab: TabItem) -> NSMenu {
        let model = AppModel.shared
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, enabled: Bool = true, _ run: @escaping () -> Void) {
            let action = VpnMenu.Action(run)
            let item = NSMenuItem(title: title, action: #selector(VpnMenu.Action.fire), keyEquivalent: "")
            item.target = action
            item.representedObject = action
            item.isEnabled = enabled
            menu.addItem(item)
        }
        if let nid = tab.nodeId {
            let n = model.node(nid)
            add(L.t("tabs.copyUsername"), enabled: !(n?.username.isEmpty ?? true)) { model.copyUser(nid) }
            add(L.t("tabs.copyPassword"), enabled: n?.password != nil) { model.copyPassword(nid) }
            menu.addItem(.separator())
            // The connection's properties, as "Edit…" in the tree.
            add(L.t("tree.properties"), enabled: n != nil) { model.edit(nid) }
            menu.addItem(.separator())
        }
        add(L.t("tabs.reconnect")) { Sessions.shared.reconnect(tab.id) }
        if tab.kind == .rdp {
            // To this tab, also when another one is in front; greyed until it is connected.
            add(L.t("menu.sendCad"), enabled: Sessions.shared.states[tab.id]?.status == .ready) {
                Sessions.shared.sendCtrlAltDel(tab: tab.id)
            }
        }
        if tab.kind == .ssh, let nid = tab.nodeId {
            add(L.t("tabs.openSftp")) { model.openSftp(for: nid, fromTab: tab.id) }
        }
        menu.addItem(.separator())
        if tab.kind == .rdp {
            add(L.t("tabs.info")) { Sessions.shared.showInfo(tab.id) }
        }
        add(L.t("tabs.close")) { model.close(tab: tab.id) }
        return menu
    }
}


struct VpnChip: View {
    let name: String
    @State private var anchor = MenuAnchor.Box()

    var body: some View {
        // A real menu, dropping down under the chip: nothing preselected, the item lit blue
        // under the pointer.
        Button { VpnMenu.show(name, under: anchor.view) } label: {
            HStack(spacing: 5) {
                Circle().fill(Color.green).frame(width: 7, height: 7)
                Text(name.vpnShown).font(.system(size: 11)).lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .background(MenuAnchor(box: anchor))
        .help(L.t("tabs.vpnTitle", name.vpnShown))
    }
}

/// Reports its left edge in window coordinates, whenever it changes (checked on every window
/// update: a toolbar item moves in the window without its own frame changing).
struct WindowX: NSViewRepresentable {
    /// The right edge instead of the left one.
    var trailing = false
    let report: (CGFloat) -> Void

    final class Probe: NSView {
        var report: ((CGFloat) -> Void)?
        var trailing = false
        private var last: CGFloat = -.greatestFiniteMagnitude

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let w = window {
                NotificationCenter.default.addObserver(self, selector: #selector(check), name: NSWindow.didUpdateNotification, object: w)
            }
            check()
        }

        override func layout() {
            super.layout()
            check()
        }

        @objc func check() {
            guard window != nil else { return }
            let x = convert(NSPoint(x: trailing ? bounds.maxX : 0, y: 0), to: nil).x
            guard abs(x - last) > 0.01 else { return }
            last = x
            // Not inside a layout pass: the report changes the model.
            DispatchQueue.main.async { [weak self] in self?.report?(x) }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let v = Probe()
        v.report = report
        v.trailing = trailing
        return v
    }

    func updateNSView(_ v: Probe, context: Context) {
        v.report = report
        v.trailing = trailing
    }
}

/// An invisible view behind a control, so a menu can drop down from it.
struct MenuAnchor: NSViewRepresentable {
    final class Box { weak var view: NSView? }
    let box: Box

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        box.view = v
        return v
    }

    func updateNSView(_ v: NSView, context: Context) { box.view = v }
}

/// The system menu with "Disconnect …", under the chip, its right edge at the chip's.
@MainActor
enum VpnMenu {
    final class Action: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func fire() { run() }
    }

    static func show(_ name: String, under view: NSView?) {
        let menu = NSMenu()
        let action = Action { VpnController.shared.disconnect(name) }
        let item = NSMenuItem(title: L.t("tabs.vpnDisconnect", name.vpnShown), action: #selector(Action.fire), keyEquivalent: "")
        item.target = action
        item.representedObject = action
        menu.addItem(item)
        guard let v = view, v.window != nil else {
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            return
        }
        let x = v.bounds.maxX - menu.size.width
        let y = v.isFlipped ? v.bounds.maxY + 4 : v.bounds.minY - 4
        menu.popUp(positioning: nil, at: NSPoint(x: x, y: y), in: v)
    }
}

/// Connected VPNs (whoever connected them); a click offers to disconnect.
struct VpnIndicator: View {
    @Environment(AppModel.self) private var model
    let vpn = VpnController.shared

    var body: some View {
        HStack(spacing: 8) {
            if model.settings.bool("vpnShowInTabBar") {
                ForEach(vpn.connected, id: \.self) { name in VpnChip(name: name) }
            }
        }
        .padding(.horizontal, 4)
    }
}
#endif
