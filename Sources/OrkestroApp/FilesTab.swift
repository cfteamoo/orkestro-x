#if os(macOS)
import AppKit
import OrkestroCore
import SwiftUI

/// The file tab: toolbar with path, the file list, transfers under it.
struct FilesTab: View {
    @Environment(AppModel.self) private var model
    let tabId: String

    var body: some View {
        let st = Sessions.shared.state(tabId)
        ZStack(alignment: .top) {
            if let s = Sessions.shared.files[tabId], s.path != nil {
                FilesBrowser(session: s, active: model.activeTabId == tabId, focusRequest: model.focusRequest)
            }
            if let st {
                let shown = Sessions.shared.files[tabId]?.path != nil
                if st.status == .connecting || (st.status == .error && !shown) {
                    ConnectingOverlay(state: st)
                } else if st.status == .closed || st.status == .error {
                    EndedCenter(state: st)
                }
            }
        }
        .onChange(of: model.settings) { FilesSession.syncParallel() }
    }
}

struct FilesBrowser: View {
    @Bindable var session: FilesSession
    let active: Bool
    let focusRequest: Int
    @State private var sortOrder = [KeyPathComparator(\RemoteEntry.sortName)]
    @State private var dragOver = false
    @FocusState private var listFocused: Bool

    private var sortKey: RemoteSortKey {
        guard let kp = sortOrder.first?.keyPath else { return .name }
        if kp == \RemoteEntry.size as PartialKeyPath<RemoteEntry> { return .size }
        if kp == \RemoteEntry.sortTime as PartialKeyPath<RemoteEntry> { return .mtime }
        if kp == \RemoteEntry.sortPerms as PartialKeyPath<RemoteEntry> { return .perms }
        if kp == \RemoteEntry.sortOwner as PartialKeyPath<RemoteEntry> { return .owner }
        return .name
    }

    private var shown: [RemoteEntry] {
        RemoteFiles.sorted(RemoteFiles.visible(session.entries, showHidden: session.showHidden), by: sortKey,
                           descending: sortOrder.first?.order == .reverse)
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            list
            if !session.transfers.isEmpty {
                Divider()
                TransfersPanel(session: session)
            }
        }
        .background(Color(nsColor: .textBackgroundColor), ignoresSafeAreaEdges: [])
        .sheet(item: $session.prompt) { _ in PromptSheet(session: session) }
        .sheet(item: $session.clash) { c in ClashSheet(session: session, clash: c) }
        .onChange(of: focusRequest) { if active { takeFocus() } }
        .onChange(of: active) { if active { takeFocus() } }
        .onChange(of: session.path) { if active { takeFocus() } }
        .onAppear { if active { takeFocus() } }
    }

    private func takeFocus() {
        DispatchQueue.main.async { listFocused = true }
    }

    // MARK: toolbar

    private var toolbar: some View {
        HStack(spacing: 4) {
            ToolIcon("chevron.left", L.t("fileTab.back"), disabled: session.back.isEmpty) { session.goBack() }
                .keyboardShortcut("[", modifiers: .command)
            ToolIcon("chevron.right", L.t("fileTab.forward"), disabled: session.forward.isEmpty) { session.goForward() }
                .keyboardShortcut("]", modifiers: .command)
            ToolIcon("arrow.up", L.t("fileTab.up"), disabled: session.path == nil || session.path == "/") { session.goUp() }
                .keyboardShortcut(.upArrow, modifiers: .command)
            breadcrumbs
            ToolIcon("arrow.clockwise", L.t("fileTab.refresh")) { session.refresh() }
                .keyboardShortcut("r", modifiers: .command)
            ToolIcon("folder.badge.plus", L.t("fileTab.newFolder")) {
                session.prompt = .init(kind: .mkdir, value: "")
            }
            .keyboardShortcut("n", modifiers: [.command, .shift, .option])
            ToolIcon("square.and.arrow.up", L.t("fileTab.upload")) { session.pickAndUpload() }
            Toggle(L.t("fileTab.hidden"), isOn: $session.showHidden)
                .toggleStyle(.checkbox)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.leading, 6)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private var breadcrumbs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                let crumbs = RemotePath.crumbs(session.path ?? "/")
                ForEach(Array(crumbs.enumerated()), id: \.offset) { i, c in
                    if i > 1 { Text("›").foregroundStyle(.tertiary) }
                    Button(c.name) { session.go(c.path) }
                        .buttonStyle(.plain)
                        .fontWeight(i == crumbs.count - 1 ? .semibold : .regular)
                        .padding(.horizontal, 3)
                        .lineLimit(1)
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 6)
        }
        .frame(height: 24)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.1)))
        .padding(.horizontal, 4)
    }

    // MARK: list

    private var list: some View {
        let rows = shown
        let hasPerms = session.entries.contains { $0.perms != nil }
        let hasOwner = session.entries.contains { $0.owner != nil }
        return Table(rows, selection: $session.selection, sortOrder: $sortOrder) {
            TableColumn(L.t("fileTab.cols.name"), value: \RemoteEntry.sortName) { e in
                HStack(spacing: 6) {
                    Image(systemName: icon(e))
                        .foregroundStyle(e.isDirLike ? Color.accentColor : Color.secondary)
                        .frame(width: 16)
                    Text(e.name).lineLimit(1).truncationMode(.middle)
                }
            }
            .width(min: 180, ideal: 320)
            TableColumn(L.t("fileTab.cols.size"), value: \RemoteEntry.size) { e in
                Text(e.isDirLike ? "—" : L.bytes(e.size)).foregroundStyle(.secondary)
            }
            .width(min: 60, ideal: 90)
            TableColumn(L.t("fileTab.cols.mtime"), value: \RemoteEntry.sortTime) { e in
                Text(e.mtime.map(Self.when) ?? "").foregroundStyle(.secondary)
            }
            .width(min: 100, ideal: 160)
            if hasPerms {
                TableColumn(L.t("fileTab.cols.perms"), value: \RemoteEntry.sortPerms) { e in
                    Text(e.perms ?? "").font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.secondary)
                }
                .width(min: 80, ideal: 110)
            }
            if hasOwner {
                TableColumn(L.t("fileTab.cols.owner"), value: \RemoteEntry.sortOwner) { e in
                    Text(e.owner ?? "").foregroundStyle(.secondary)
                }
                .width(min: 60, ideal: 100)
            }
        }
        .contextMenu(forSelectionType: String.self) { ids in
            menu(for: ids)
        } primaryAction: { ids in
            if ids.count == 1, let name = ids.first, let e = session.entry(name) { session.activate(e) }
        }
        .onDeleteCommand { session.remove(session.selectedEntries) }
        .focused($listFocused)
        .opacity(session.loading ? 0.6 : 1)
        .overlay {
            if let err = session.error {
                Text(err).foregroundStyle(.red).padding().textSelection(.enabled)
            } else if !session.loading && rows.isEmpty {
                Text(L.t("fileTab.empty")).foregroundStyle(.tertiary)
            }
        }
        .overlay {
            if dragOver, let p = session.path {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(Text(L.t("fileTab.dropHint", p)).foregroundStyle(Color.accentColor))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            session.upload(files)
            return true
        } isTargeted: { dragOver = $0 }
    }

    private func icon(_ e: RemoteEntry) -> String {
        if e.isDirLike { return e.kind == .link ? "folder.badge.questionmark" : "folder.fill" }
        if e.kind == .link { return "doc.badge.arrow.up" }
        return "doc"
    }

    /// "Today, 10:30" / "Yesterday, 10:30" / "15 Jan 2024, 10:30".
    static func when(_ d: Date) -> String {
        let locale = Locale(identifier: L.lang == .ru ? "ru_RU" : "en_US")
        let time = d.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(locale))
        if Calendar.current.isDateInToday(d) { return L.t("home.today", time) }
        if Calendar.current.isDateInYesterday(d) { return L.t("home.yesterday", time) }
        return d.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale))
    }

    // MARK: menus

    @ViewBuilder
    private func menu(for ids: Set<String>) -> some View {
        let picked = session.entries.filter { ids.contains($0.name) }
        if picked.isEmpty {
            Button(L.t("fileTab.newFolder")) { session.prompt = .init(kind: .mkdir, value: "") }
            Button(L.t("fileTab.upload")) { session.pickAndUpload() }
            Button(L.t("fileTab.refresh")) { session.refresh() }
            if session.canTerminal {
                Divider()
                Button(L.t("fileTab.menu.openTerminal")) { session.openTerminal(session.path ?? "/") }
            }
        } else {
            let many = picked.count > 1
            let e = picked[0]
            let isFile = !e.isDirLike
            Button("\(L.t("fileTab.menu.edit")) — \(L.t("fileTab.menu.editHint"))") { session.open(e, edit: true) }
                .disabled(many || !isFile)
            Button(L.t("fileTab.menu.open")) { isFile ? session.open(e, edit: false) : session.go(session.full(e)) }
                .disabled(many)
            Button(L.t("fileTab.menu.download")) { session.download(picked) }
            Divider()
            Button(L.t("fileTab.menu.rename")) { session.prompt = .init(kind: .rename, entry: e, value: e.name) }
                .disabled(many)
            if let p = e.perms {
                Button(L.t("fileTab.menu.perms")) {
                    session.prompt = .init(kind: .chmod, entry: e, value: RemoteFiles.permsToOctal(p))
                }
                .disabled(many)
            }
            Button(L.t("fileTab.menu.copyPath")) { session.copyPath(e) }
                .disabled(many)
            if session.canTerminal {
                Divider()
                Button(L.t("fileTab.menu.openTerminal")) {
                    session.openTerminal(isFile ? (session.path ?? "/") : session.full(e))
                }
            }
            Divider()
            Button(L.t("fileTab.menu.delete"), role: .destructive) { session.remove(picked) }
        }
    }
}

private struct ToolIcon: View {
    let symbol: String
    let title: String
    let disabled: Bool
    let action: () -> Void

    init(_ symbol: String, _ title: String, disabled: Bool = false, action: @escaping () -> Void) {
        self.symbol = symbol
        self.title = title
        self.disabled = disabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .disabled(disabled)
        .help(title)
    }
}

/// New folder / rename / permissions.
private struct PromptSheet: View {
    @Bindable var session: FilesSession

    var body: some View {
        if let p = session.prompt {
            VStack(alignment: .leading, spacing: 10) {
                Text(title(p)).font(.headline)
                Text(label(p)).font(.system(size: 12)).foregroundStyle(.secondary)
                TextField("", text: Binding(
                    get: { session.prompt?.value ?? "" },
                    set: { session.prompt?.value = $0; session.prompt?.error = nil }
                ))
                .textFieldStyle(.roundedBorder)
                .font(p.kind == .chmod ? .system(.body, design: .monospaced) : .body)
                .onSubmit { session.runPrompt() }
                if let e = p.error {
                    Text(e).font(.system(size: 11)).foregroundStyle(.red)
                } else if p.kind == .chmod {
                    Text(L.t("fileTab.permsHint")).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button(L.t("common.cancel")) { session.prompt = nil }.keyboardShortcut(.cancelAction)
                    Button(L.t("common.ok")) { session.runPrompt() }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(width: 380)
        }
    }

    private func title(_ p: FilesSession.Prompt) -> String {
        switch p.kind {
        case .mkdir: return L.t("fileTab.newFolder")
        case .rename: return L.t("fileTab.menu.rename").replacingOccurrences(of: "…", with: "")
        case .chmod: return L.t("fileTab.permsTitle", p.entry?.name ?? "")
        }
    }

    private func label(_ p: FilesSession.Prompt) -> String {
        switch p.kind {
        case .mkdir: return L.t("fileTab.folderName")
        case .rename: return L.t("fileTab.newName")
        case .chmod: return L.t("fileTab.cols.perms")
        }
    }
}

/// Names already in the folder: Replace / Skip.
private struct ClashSheet: View {
    let session: FilesSession
    let clash: FilesSession.Clash

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L.t("fileTab.clashTitle")).font(.headline)
            Text(L.t("fileTab.clashText", clash.names.map { "«\($0)»" }.joined(separator: ", ")))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L.t("common.cancel")) { session.clash = nil }.keyboardShortcut(.cancelAction)
                Button(L.t("fileTab.skip")) { session.resolveClash(clash, replace: false) }
                Button(L.t("fileTab.replace")) { session.resolveClash(clash, replace: true) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

/// Transfers under the list: progress, results, cancel, Show in Finder.
private struct TransfersPanel: View {
    let session: FilesSession

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(L.t("fileTab.transfers")).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                if session.transfers.contains(where: \.finished) {
                    Button(L.t("fileTab.clear")) { session.clearFinished() }
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                }
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(session.transfers.reversed()) { t in row(t) }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(maxHeight: 180)
    }

    private func row(_ t: TransferInfo) -> some View {
        let pct = t.total > 0 ? min(100, Int(Double(t.done) / Double(t.total) * 100)) : 0
        return HStack(spacing: 10) {
            Image(systemName: t.direction == .up ? "arrow.up" : "arrow.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 14)
            HStack(spacing: 0) {
                Text(t.name)
                if !t.target.isEmpty && t.purpose == .normal {
                    Text("  →  \(t.target)").foregroundStyle(.tertiary)
                }
            }
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)
            .help(t.target)
            if t.state == .running {
                ProgressView(value: Double(pct), total: 100).frame(width: 140).controlSize(.small)
            }
            Text(status(t, pct: pct))
                .foregroundStyle(t.state == .error ? Color.red : t.state == .done ? Color.green : Color.secondary)
                .lineLimit(1)
                .frame(minWidth: 80, maxWidth: .infinity, alignment: .leading)
                .help(t.error ?? "")
            if t.state == .done && t.direction == .down && t.purpose == .normal, let local = t.local {
                Button(L.t("fileTab.show")) { NSWorkspace.shared.activateFileViewerSelecting([local]) }
                    .buttonStyle(.link)
            }
            if t.state == .running || t.state == .queued {
                Button {
                    session.cancel(t.id)
                } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                }
                .buttonStyle(.borderless)
                .help(L.t("fileTab.cancel"))
            }
        }
        .font(.system(size: 12))
        .frame(height: 24)
    }

    private func status(_ t: TransferInfo, pct: Int) -> String {
        switch t.state {
        case .running:
            let secs = max(0.5, Date().timeIntervalSince(t.startedAt ?? Date()))
            return L.t("fileTab.progress", pct, L.bytes(t.done), L.bytes(t.total), L.bytes(Int64(Double(t.done) / secs)))
        case .queued: return L.t("fileTab.queued")
        case .canceled: return L.t("fileTab.canceled")
        case .error: return L.t("fileTab.failed", t.error ?? "")
        case .done:
            if t.purpose == .edit && t.direction == .up { return L.t("fileTab.editedBack") }
            if t.purpose != .normal { return L.t("fileTab.opened") }
            if t.direction == .down { return L.t("fileTab.savedTo", (t.target as NSString).lastPathComponent) }
            return L.t("fileTab.done")
        }
    }
}
#endif
