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
                guard let id = ids.first else { return false }
                model.move(id, to: nil, before: nil)
                return true
            }
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onKeyPress(.upArrow) { step(-1, rows); return .handled }
            .onKeyPress(.downArrow) { step(1, rows); return .handled }
            .onKeyPress(.leftArrow) { setCollapsed(true); return .handled }
            .onKeyPress(.rightArrow) { setCollapsed(false); return .handled }
            .onKeyPress(.return) {
                guard model.renamingId == nil, let id = model.selectedId else { return .ignored }
                model.open(id)
                return .handled
            }
            .onChange(of: model.selectedId) { _, id in
                if let id { withAnimation(nil) { proxy.scrollTo(id) } }
            }
            .contextMenu {
                Menu(L.t("tree.add")) { AddMenuItems() }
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

    private func step(_ d: Int, _ rows: [(node: Node, depth: Int)]) {
        guard !rows.isEmpty else { return }
        let i = rows.firstIndex { $0.node.id == model.selectedId } ?? (d > 0 ? -1 : rows.count)
        let j = min(max(i + d, 0), rows.count - 1)
        model.selectedId = rows[j].node.id
    }

    private func setCollapsed(_ c: Bool) {
        guard let n = model.selected else { return }
        if n.isFolder, n.collapsed != c {
            model.toggleCollapsed(n.id)
        } else if c, let p = n.parentId {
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
    @State private var dropTarget = false
    @FocusState private var renameFocused: Bool

    var body: some View {
        let s = model.settings
        let selected = model.selectedId == node.id
        let live = model.openNodeIds.contains(node.id)
        let rowHeight = CGFloat(s.int("listRowHeight"))
        let iconSize = CGFloat(s.int("listIconSize"))
        HStack(spacing: 4) {
            if node.isFolder {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(node.collapsed ? 0 : 90))
                    .frame(width: 12)
                    .contentShape(Rectangle())
                    .onTapGesture { model.toggleCollapsed(node.id) }
            } else {
                Spacer().frame(width: 12)
            }
            Image(systemName: symbol(for: node.kind))
                .symbolVariant(live ? .fill : .none)
                .font(.system(size: iconSize * 0.8, weight: iconWeight))
                .foregroundStyle(live ? Color.green : iconColor)
                .frame(width: iconSize, height: iconSize)
            if model.renamingId == node.id {
                TextField("", text: $renameText)
                    .textFieldStyle(.plain)
                    .focused($renameFocused)
                    .onAppear {
                        renameText = node.name
                        renameFocused = true
                    }
                    .onSubmit { model.rename(node.id, to: renameText) }
                    .onExitCommand { model.renamingId = nil }
            } else {
                Text(node.name)
                    .font(.system(size: CGFloat(s.int("listFontSize")), weight: fontWeight))
                    .tracking(tracking)
                    .foregroundStyle(selected ? Color.white : (s.string("contrast") == "normal" ? Color.secondary : Color.primary))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, CGFloat(depth) * 16 + 4)
        .padding(.trailing, 6)
        .frame(height: rowHeight)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(selected ? Color.accentColor : (dropTarget ? Color.accentColor.opacity(0.18) : Color.clear))
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.open(node.id) }
        .simultaneousGesture(TapGesture().onEnded { model.selectedId = node.id })
        .draggable(node.id) {
            Label(node.name, systemImage: symbol(for: node.kind)).padding(4)
        }
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first, id != node.id else { return false }
            if node.isFolder {
                model.move(id, to: node.id, before: nil)
            } else {
                model.move(id, to: node.parentId, before: node.id)
            }
            return true
        } isTargeted: { dropTarget = $0 }
        .contextMenu { TreeContextMenu(node: node) }
        .help(node.isFolder ? node.name : "\(node.name) — \(node.host)")
    }

    private var iconColor: Color {
        let s = model.settings
        if s.string("iconColorMode") == "type" {
            return Palette.color(s.typeColor(node.kind), custom: s.typeCustomColor(node.kind))
        }
        return Palette.color(s.int("iconColor"), custom: s.string("iconCustomColor"))
    }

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
        default: return model.settings.string("listTextRendering") == "thin" ? .light : .regular
        }
    }

    private var tracking: CGFloat {
        switch model.settings.string("listLetterSpacing") {
        case "tight": return -0.2
        case "tighter": return -0.4
        default: return 0
        }
    }
}

struct TreeContextMenu: View {
    @Environment(AppModel.self) private var model
    let node: Node

    var body: some View {
        if !node.isFolder {
            Button(L.t("tree.open")) { model.open(node.id) }
            Button(L.t("tree.openAnother")) { model.open(node.id, another: true) }
            if node.kind == .ssh {
                Button(L.t("tree.openSftp")) { model.openSftp(for: node.id) }
            }
            Divider()
            Button(L.t("tree.copyUsername")) { model.copyUser(node.id) }
            Button(L.t("tree.copyPassword")) { model.copyPassword(node.id) }
            Divider()
        }
        if node.isFolder {
            Menu(L.t("tree.add")) { AddMenuItems(parent: node.id) }
            Divider()
        }
        Button(L.t("tree.properties")) { model.edit(node.id) }
        if !node.isFolder {
            Button(L.t("tree.duplicate")) { model.duplicate(node.id) }
        }
        Button(L.t("tree.rename")) { model.renamingId = node.id }
        if node.isFolder {
            Menu(L.t("tree.exportMenu")) {
                Button(L.t("tree.exportFolderRdm")) { ImportExport.shared.export(format: .rdm, folderIds: [node.id]) }
                Button(L.t("tree.exportFolderShare")) { ImportExport.shared.export(format: .share, folderIds: [node.id]) }
            }
        }
        Divider()
        Button(L.t("tree.delete"), role: .destructive) { model.delete(node.id) }
    }
}
#endif
