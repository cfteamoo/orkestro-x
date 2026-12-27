#if os(macOS)
import AppKit
import OrkestroCore
import SwiftUI

/// The folder/connection tree: selection, disclosure, double click to connect, context menu,
/// inline rename, drag and drop, arrow keys.
struct TreeView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool

    var body: some View {
        let rows = Tree.flatten(model.nodes, manual: model.settings.sortManual)
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows, id: \.node.id) { row in
                        TreeRow(node: row.node, depth: row.depth)
                            .id(row.node.id)
                    }
                    if rows.isEmpty { emptyHint }
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 6)
            }
            .scrollIndicators(.automatic)
            .contentShape(Rectangle())
            .onTapGesture { model.selectedId = nil }
            .dropDestination(for: String.self) { ids, _ in
                guard !model.treeLocked, let id = ids.first else { return false }
                model.move(id, to: nil, before: nil)
                return true
            }
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onChange(of: focused) { _, f in model.treeFocused = f }
            .onChange(of: model.treeFocusRequest) { focused = true }
            .onKeyPress { press in keyPress(press, rows) }
            .onChange(of: model.selectedId) { _, id in
                if let id { withAnimation(nil) { proxy.scrollTo(id) } }
            }
            // Empty space: the create items, then the drag lock — the same setting as Settings →
            // Order (1.1, as the Windows app); a check mark beside it while it is on.
            .contextMenu {
                Button(L.t("menu.newFolder")) { model.newItem(.folder, parent: .some(nil)) }
                Button(L.t("menu.newRdp")) { model.newItem(.rdp, parent: .some(nil)) }
                Button(L.t("menu.newSsh")) { model.newItem(.ssh, parent: .some(nil)) }
                Button(L.t("menu.newFtp")) { model.newItem(.ftp, parent: .some(nil)) }
                Divider()
                Toggle(L.t("tree.dragLock"), isOn: Binding(
                    get: { model.treeLocked },
                    set: { v in
                        // Lifted for a time and ticked again: locked at once.
                        if v { model.lockDraggingNow() }
                        model.updateSettings { $0.set("treeDragLock", v) }
                    }))
            }
        }
    }

    private var emptyHint: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(L.t("tree.empty.0"))
            Text(L.t("tree.empty.1"))
            Text(L.t("tree.empty.2"))
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(12)
    }

    /// Keys as in Orkestro: arrows move and open/close folders, Enter renames, ⌘⌫ / ⌦ delete,
    /// ⌘D duplicates, ⌘O opens the properties.
    private func keyPress(_ press: KeyPress, _ rows: [(node: Node, depth: Int)]) -> KeyPress.Result {
        guard model.renamingId == nil else { return .ignored }
        let cmd = press.modifiers.contains(.command)
        switch press.key {
        case .upArrow: step(-1, rows)
        case .downArrow: step(1, rows)
        case .leftArrow: setCollapsed(true)
        case .rightArrow: expandOrEnter(rows)
        case .return:
            guard let id = model.selectedId else { return .ignored }
            model.renamingId = id
        case .delete where cmd, .deleteForward:
            guard let id = model.selectedId else { return .ignored }
            model.delete(id)
        case KeyEquivalent("d") where cmd:
            guard let n = model.selected, !n.isFolder else { return .ignored }
            model.duplicate(n.id)
        case KeyEquivalent("o") where cmd:
            guard let id = model.selectedId else { return .ignored }
            model.edit(id)
        default:
            return .ignored
        }
        return .handled
    }

    /// → on a closed folder opens it; on an open one moves into its first item.
    private func expandOrEnter(_ rows: [(node: Node, depth: Int)]) {
        guard let n = model.selected, n.isFolder else { return }
        if n.collapsed {
            model.toggleCollapsed(n.id)
        } else if let i = rows.firstIndex(where: { $0.node.id == n.id }), i + 1 < rows.count, rows[i + 1].node.parentId == n.id {
            model.selectedId = rows[i + 1].node.id
        }
    }

    private func step(_ d: Int, _ rows: [(node: Node, depth: Int)]) {
        guard !rows.isEmpty else { return }
        let i = rows.firstIndex { $0.node.id == model.selectedId } ?? (d > 0 ? -1 : rows.count)
        let j = min(max(i + d, 0), rows.count - 1)
        model.selectedId = rows[j].node.id
    }

    /// ← closes an open folder, else goes to the folder above.
    private func setCollapsed(_ c: Bool) {
        guard let n = model.selected else { return }
        if n.isFolder, !n.collapsed {
            model.toggleCollapsed(n.id)
        } else if let p = n.parentId {
            model.selectedId = p
        }
    }
}

struct AddMenuItems: View {
    @Environment(AppModel.self) private var model
    /// Folder that gets the new item; nil = the top level.
    var parent: String? = nil
    var body: some View {
        Button(L.t("tree.addFolder")) { model.newItem(.folder, parent: .some(parent)) }
        Divider()
        Button(L.t("tree.addRdp")) { model.newItem(.rdp, parent: .some(parent)) }
        Button(L.t("tree.addSsh")) { model.newItem(.ssh, parent: .some(parent)) }
        Button(L.t("tree.addFtp")) { model.newItem(.ftp, parent: .some(parent)) }
    }
}

struct TreeRow: View {
    @Environment(AppModel.self) private var model
    let node: Node
    let depth: Int
    @State private var renameText = ""
    @FocusState private var renameFocused: Bool
    /// The pointer is on the icon.
    @State private var overIcon = false
    /// The last click on this row.
    @State private var lastClick = (at: Date.distantPast, point: CGPoint.zero)

    var body: some View {
        let s = model.settings
        let selected = model.selectedId == node.id
        // While its name is edited the row looks like a text field — the field's own background
        // with an accent outline, as in Finder — not like a selected row: the caret is drawn in
        // the accent colour and could not be seen on the accent fill (up to 0.68).
        let renaming = model.renamingId == node.id
        // Selected in a focused list: blue with white; otherwise grey (as in Orkestro).
        let active = selected && model.treeFocused && !renaming
        let live = model.openNodeIds.contains(node.id)
        let rowHeight = CGFloat(s.int("listRowHeight"))
        let iconSize = CGFloat(s.int("listIconSize"))
        let drop = model.treeDrop?.id == node.id ? model.treeDrop?.pos : nil
        HStack(spacing: 4) {
            if node.isFolder {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(node.collapsed ? 0 : 90))
                    .foregroundStyle(active ? Color.white : Color.secondary)
                    .frame(width: 12)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        select()
                        model.toggleCollapsed(node.id)
                    }
            } else {
                Spacer().frame(width: 12)
            }
            // The selected row's icon opens the properties, connections and folders alike; under
            // the pointer it says so (the owner, 23.12, instead of a pencil at the row's end). On
            // any other row a double click on the icon does.
            // The click itself is the row's (clicked()): no button inside, so nothing waits.
            icon(live: live, active: active, info: iconIsButton && selected && !renaming && overIcon, size: iconSize)
                .contentShape(Rectangle())
                .onHover { overIcon = $0 }
                .help(iconIsButton && selected ? L.t("tree.properties") : tip)
            if model.renamingId == node.id {
                TextField("", text: $renameText)
                    .textFieldStyle(.plain)
                    .focused($renameFocused)
                    .onAppear {
                        renameText = node.name
                        renameFocused = true
                        // The whole name selected, ready to type over.
                        DispatchQueue.main.async { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) }
                    }
                    .onSubmit { model.rename(node.id, to: renameText) }
                    .onExitCommand { model.renamingId = nil }
            } else {
                Text(node.name.isEmpty ? L.t("common.unnamed") : node.name)
                    .font(.system(size: CGFloat(s.int("listFontSize")), weight: live ? liveWeight : fontWeight))
                    .foregroundStyle(active ? Color.white : (s.string("contrast") == "normal" ? Color.primary : DialogColors.strongText))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, CGFloat(depth) * 16 + 4)
        .padding(.trailing, 6)
        .frame(height: rowHeight)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(renaming ? Color(nsColor: .textBackgroundColor)
                      : active ? Color.accentColor : selected ? Color.primary.opacity(0.12) : Color.clear)
        )
        .overlay {
            if renaming {
                RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor, lineWidth: 1.5)
            }
        }
        .overlay {
            if drop == .into {
                RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor, lineWidth: 2)
            }
        }
        .overlay(alignment: drop == .before ? .top : .bottom) {
            if drop == .before || drop == .after {
                Capsule().fill(Color.accentColor).frame(height: 2)
                    .padding(.leading, CGFloat(depth) * 16 + 4)
                    .offset(y: drop == .before ? -1 : 1)
            }
        }
        .contentShape(Rectangle())
        // Where it hit decides: the properties on the icon, the connection anywhere else. By the double
        // click's own place, not by what clicked() saw: macOS may give the second click to this one
        // alone, and then nothing happened on the icon (1.2-beta6).
        .gesture(SpatialTapGesture(count: 2).onEnded { click in
            if onIcon(click.location, size: iconSize) { openProperties() } else { model.open(node.id) }
        })
        .simultaneousGesture(SpatialTapGesture().onEnded { clicked($0.location, live: live, iconSize: iconSize) })
        .accessibilityAction(named: L.t("tree.properties")) { model.edit(node.id) }
        .modifier(TreeDragSource(node: node, symbol: symbol(for: node.kind), locked: model.treeLocked))
        .onDrop(of: [.plainText, .utf8PlainText, .text], delegate: TreeRowDrop(node: node, height: rowHeight, model: model))
        .contextMenu { TreeContextMenu(node: node) }
        .help(tip)
        .popover(isPresented: Binding(get: { model.dragNotice == node.id },
                                      set: { if !$0, model.dragNotice == node.id { model.dragNotice = nil } }),
                 arrowEdge: .trailing) { DragLockNotice() }
    }

    /// Settings → Icons; off: the icon is a part of the row like the name.
    private var iconIsButton: Bool { model.settings.bool("iconOpensProperties") }

    private var tip: String { node.isFolder ? node.name : "\(node.name) — \(node.host)" }

    /// A click on the row, at once (a double click comes as two of them; on the name it connects
    /// besides, on the icon it opens the properties — the owner, 23.12).
    private func clicked(_ point: CGPoint, live: Bool, iconSize: CGFloat) {
        let now = Date()
        // The second click of a double click is not a click of its own.
        let second = now.timeIntervalSince(lastClick.at) < NSEvent.doubleClickInterval
            && hypot(point.x - lastClick.point.x, point.y - lastClick.point.y) < 5
        lastClick = (now, point)
        if onIcon(point, size: iconSize) {
            // The icon of any other row only selects it: going to its tab, as a click on the name
            // does, would leave the tab on screen on the way to the properties.
            if second || model.selectedId == node.id { openProperties() } else { select() }
            return
        }
        select()
        // A click on an open connection switches to its tab instead of reconnecting.
        if live { model.focusTab(of: node.id) }
    }

    private func onIcon(_ point: CGPoint, size: CGFloat) -> Bool {
        // The row's own edge, the arrow's place and the gap after it (see body).
        let left = CGFloat(depth) * 16 + 4 + 12 + 4
        return iconIsButton && model.renamingId != node.id && (left...(left + size)).contains(point.x)
    }

    /// From the icon. Both clicks of a double click may ask for it: once is enough.
    private func openProperties() {
        guard model.editing == nil else { return }
        model.selectedId = node.id
        model.edit(node.id, keyboardBack: true)
    }

    private func select() {
        model.selectedId = node.id
        model.treeFocusRequest += 1
    }

    /// The kind's icon; an open (or opening) connection: green outline over a light green tint.
    /// `info`: the sign that a click on it opens the properties.
    @ViewBuilder
    private func icon(live: Bool, active: Bool, info: Bool, size: CGFloat) -> some View {
        let font = Font.system(size: size * 0.8, weight: iconWeight)
        if info {
            let color: Color = live && !node.isFolder ? LiveIcon.stroke : iconColor
            Image(systemName: "info.circle")
                .font(font)
                .foregroundStyle(active ? Color.white : color)
                .frame(width: size, height: size)
        } else if live && !node.isFolder {
            // Outline only, in one colour (macOS would tint the screen of the monitor icon).
            LiveIcon(kind: node.kind, color: active ? .white : LiveIcon.stroke, size: size)
        } else {
            Image(systemName: symbol(for: node.kind))
                .symbolVariant(.none)
                .symbolRenderingMode(.monochrome)
                .font(font)
                .foregroundStyle(active ? Color.white : iconColor)
                .frame(width: size, height: size)
        }
    }

    /// Open connections are written bolder (at least semibold).
    private var liveWeight: Font.Weight {
        fontWeight == .bold || fontWeight == .heavy ? fontWeight : .semibold
    }

    private var iconColor: Color { treeIconColor(model.settings, node.kind) }

    private var iconWeight: Font.Weight {
        switch model.settings.string("iconWeight") {
        case "bold": return .semibold
        case "heavy": return .bold
        default: return .regular
        }
    }

    private var fontWeight: Font.Weight {
        switch model.settings.string("listFontWeight") {
        case "medium": return .medium
        case "semibold": return .semibold
        default: return .regular
        }
    }
}

/// An open connection's icon, drawn as Orkestro's: a green outline with a light green tint inside
/// the screen (RDP), the terminal window (SSH) or the drive (FTP).
struct LiveIcon: View {
    static let stroke = Color(red: 0x28 / 255, green: 0xB1 / 255, blue: 0x4C / 255)
    static let tint = Color(red: 48 / 255, green: 209 / 255, blue: 88 / 255).opacity(0.18)
    let kind: NodeKind
    let color: Color
    let size: CGFloat

    var body: some View {
        Canvas { ctx, sz in
            let k = sz.width / 24
            func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x * k, y: y * k, width: w * k, height: h * k) }
            func p(_ pts: [(CGFloat, CGFloat)]) -> Path {
                var path = Path()
                path.move(to: CGPoint(x: pts[0].0 * k, y: pts[0].1 * k))
                for q in pts.dropFirst() { path.addLine(to: CGPoint(x: q.0 * k, y: q.1 * k)) }
                return path
            }
            let style = StrokeStyle(lineWidth: 1.75 * k, lineCap: .round, lineJoin: .round)
            let shape: Path
            var lines: [Path] = []
            switch kind {
            case .rdp:
                shape = Path(roundedRect: r(2, 3, 20, 14), cornerRadius: 2 * k)
                lines = [p([(8, 21), (16, 21)]), p([(12, 17), (12, 21)])]
            case .ssh:
                shape = Path(roundedRect: r(3, 3, 18, 18), cornerRadius: 2 * k)
                lines = [p([(7, 11), (9, 9), (7, 7)]), p([(11, 13), (15, 13)])]
            default:
                shape = Path(roundedRect: r(2, 12, 20, 8), cornerRadius: 2 * k)
                lines = [p([(5.5, 12), (8, 5), (16, 5), (18.5, 12)]), p([(6, 16), (6.01, 16)]), p([(10, 16), (10.01, 16)])]
            }
            ctx.fill(shape, with: .color(color == .white ? Color.white.opacity(0.25) : Self.tint))
            ctx.stroke(shape, with: .color(color), style: style)
            for l in lines { ctx.stroke(l, with: .color(color), style: style) }
        }
        .frame(width: size, height: size)
    }
}

/// Icon colour from the settings: one colour, or by connection type.
func treeIconColor(_ s: OrkestroCore.Settings, _ kind: NodeKind) -> Color {
    if s.string("iconColorMode") == "type" {
        return Palette.color(s.typeColor(kind), custom: s.typeCustomColor(kind))
    }
    return Palette.color(s.int("iconColor"), custom: s.string("iconCustomColor"))
}

/// "Connect With": the programs macOS has for .rdp files, the default one first, and "Other…".
struct OpenInItems: View {
    let node: Node

    var body: some View {
        let apps = ExternalRdp.apps()
        ForEach(apps) { app in
            Button(app.isDefault ? L.t("tree.openInDefault", app.name) : app.name) { ExternalRdp.connect(node, with: app.url) }
        }
        if !apps.isEmpty { Divider() }
        Button(L.t("tree.openInOther")) { ExternalRdp.chooseAndOpen(node) }
    }
}

/// Right-click menu, in Orkestro's order.
struct TreeContextMenu: View {
    @Environment(AppModel.self) private var model
    let node: Node

    var body: some View {
        // The owner's order (19.12): what is copied, connecting, the name, deleting, and the
        // notes and properties last. A folder: the same, without the first two groups.
        if node.isFolder {
            Menu(L.t("tree.add")) { AddMenuItems(parent: node.id) }
            Button(L.t("tree.rename")) { model.renamingId = node.id }
                .keyboardShortcut(.return, modifiers: [])
            Divider()
            Button(L.t("tree.importFolder")) { ImportExport.shared.importFile(target: node.id) }
            Menu(L.t("tree.exportMenu")) {
                Button(L.t("tree.exportFolderRdm")) { ImportExport.shared.export(format: .rdm, folderIds: [node.id]) }
                Button(L.t("tree.exportFolderShare")) { ImportExport.shared.export(format: .share, folderIds: [node.id]) }
            }
        } else {
            Button(L.t("tree.copyUsername")) { model.copyUser(node.id) }
                .disabled(node.username.isEmpty)
            Button(L.t("tree.copyPassword")) { model.copyPassword(node.id) }
                .disabled(node.password == nil)
            // The address, with ":port" when the port is not the usual one.
            Button(L.t("tree.copyAddress")) { model.copyAddress(node.id) }
                .disabled(node.host.isEmpty)
            Divider()
            Button(L.t("tree.open")) { model.open(node.id) }
            // A tab of its own that asks for the user and the password; nothing saved is used.
            Button(L.t("tree.openAs")) { model.open(node.id, asAnother: true) }
            if node.kind == .rdp {
                // Another RDP program, with the address and the port only.
                Menu(L.t("tree.openIn")) { OpenInItems(node: node) }
            }
            if node.kind == .ssh {
                // A second session only while one is open.
                Button(L.t("tree.openAnother")) { model.open(node.id, another: true) }
                    .disabled(!hasOpenSsh)
                Button(L.t("tree.openSftp")) { model.openSftp(for: node.id) }
            }
            Divider()
            Button(L.t("tree.rename")) { model.renamingId = node.id }
                .keyboardShortcut(.return, modifiers: [])
            Button(L.t("tree.duplicate")) { model.duplicate(node.id) }
                .keyboardShortcut("d", modifiers: .command)
        }
        Divider()
        Button(L.t("tree.delete"), role: .destructive) { model.delete(node.id) }
            .keyboardShortcut(.delete, modifiers: .command)
        Divider()
        // "Open Documentation" only while it is turned on in Settings (General → Documentation).
        if !node.isFolder, model.settings.docsEnabled {
            Button(L.t("tree.openDocs")) { Docs.open(node, model: model) }
        }
        Button(L.t("tree.properties")) { model.edit(node.id) }
            .keyboardShortcut("o", modifiers: .command)
    }

    private var hasOpenSsh: Bool {
        model.tabs.contains { t in
            guard t.kind == .ssh, t.nodeId == node.id else { return false }
            let st = Sessions.shared.status(t.id)
            return st == .ready || st == .connecting
        }
    }
}

/// Drop on a row: before / after (connections: top / bottom half), or into a folder (its middle).
/// A row of the tree can be picked up with the mouse — unless Settings → Order → "Lock dragging
/// in the tree" is on: then it is not a drag source at all, so a slip of the mouse while
/// clicking moves nothing.
/// Beside the row the user has tried to drag twice while dragging is locked. The cross, or a click
/// anywhere else, closes it, and the lock stays.
struct DragLockNotice: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                Text(L.t("dragLock.title")).font(.headline)
                Spacer(minLength: 8)
                Button { model.dragNotice = nil } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(L.t("common.close"))
            }
            Text(L.t("dragLock.text")).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(L.t("dragLock.allow")) { model.allowDragging(minutes: 10) }
                    .buttonStyle(.borderedProminent)
                Button(L.t("dragLock.allowHour")) { model.allowDragging(minutes: 60) }
            }
            .padding(.top, 6)
        }
        .padding(16)
        .frame(width: 350, alignment: .leading)
    }
}

struct TreeDragSource: ViewModifier {
    let node: Node
    let symbol: String
    let locked: Bool
    /// The row is being pulled although it is locked (false again when the button is let go).
    @GestureState private var pulled = false

    func body(content: Content) -> some View {
        if locked {
            content
                .simultaneousGesture(DragGesture(minimumDistance: 8).updating($pulled) { _, state, _ in state = true })
                // Told when the button is let go: a notice under a pressed button would go at once.
                .onChange(of: pulled) { _, now in
                    if !now, AppModel.shared.renamingId != node.id { AppModel.shared.dragRefused(node.id) }
                }
        } else {
            content.draggable(node.id) {
                Label(node.name, systemImage: symbol).padding(4)
            }
        }
    }
}

struct TreeRowDrop: DropDelegate {
    let node: Node
    let height: CGFloat
    let model: AppModel

    @MainActor private func position(_ info: DropInfo) -> TreeDrop.Position {
        let y = info.location.y
        if node.isFolder {
            if y < height * 0.25 { return .before }
            if y > height * 0.75 { return .after }
            return .into
        }
        return y < height / 2 ? .before : .after
    }

    @MainActor func dropUpdated(info: DropInfo) -> DropProposal? {
        if model.treeLocked { return DropProposal(operation: .forbidden) }
        model.treeDrop = TreeDrop(id: node.id, pos: position(info))
        return DropProposal(operation: .move)
    }

    @MainActor func dropExited(info: DropInfo) {
        if model.treeDrop?.id == node.id { model.treeDrop = nil }
    }

    @MainActor func performDrop(info: DropInfo) -> Bool {
        if model.treeLocked { return false }
        let pos = position(info)
        let target = node.id
        model.treeDrop = nil
        guard let provider = info.itemProviders(for: [.plainText, .utf8PlainText, .text]).first else { return false }
        _ = provider.loadObject(ofClass: NSString.self) { obj, _ in
            guard let id = obj as? String else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { AppModel.shared.drop(id, on: target, at: pos) }
            }
        }
        return true
    }
}
#endif
