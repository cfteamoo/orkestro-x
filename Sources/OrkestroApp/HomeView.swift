#if os(macOS)
import AppKit
import OrkestroCore
import SwiftUI

/// Home tab: search across connections, totals and a status line.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var searchFocused: Bool
    @State private var highlighted = 0

    var body: some View {
        @Bindable var model = model
        let results = Tree.search(model.nodes, model.query)
        VStack(spacing: 18) {
            Spacer().frame(height: 60)
            TextField(L.t("home.search"), text: $model.query)
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .frame(maxWidth: 480)
                .focused($searchFocused)
                .onSubmit {
                    guard results.indices.contains(highlighted) else { return }
                    let n = results[highlighted]
                    if n.isFolder { model.reveal(n.id) } else { model.open(n.id) }
                }
                .onKeyPress(.downArrow) { highlighted = min(highlighted + 1, max(results.count - 1, 0)); return .handled }
                .onKeyPress(.upArrow) { highlighted = max(highlighted - 1, 0); return .handled }
                .onChange(of: model.query) { highlighted = 0 }
                // Esc clears the search.
                .onExitCommand { model.query = "" }
            if !model.query.trimmingCharacters(in: .whitespaces).isEmpty {
                resultsList(results)
            } else {
                totals
            }
            Spacer()
            statusLine
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DialogColors.page(model.tabColors), ignoresSafeAreaEdges: [])
        .onChange(of: model.focusSearch) {
            if model.activeTabId != "home" { model.select(tab: "home") }
            searchFocused = true
        }
    }

    private func resultsList(_ results: [Node]) -> some View {
        Group {
            if results.isEmpty {
                Text(L.t("home.nothingFound")).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(spacing: 1) {
                        ForEach(Array(results.prefix(50).enumerated()), id: \.element.id) { i, n in
                            HStack(spacing: 10) {
                                Image(systemName: symbol(for: n.kind))
                                    .foregroundStyle(treeIconColor(model.settings, n.kind))
                                    .frame(width: 18)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(n.name.isEmpty ? L.t("common.unnamed") : n.name).lineLimit(1)
                                    let sub = subtitle(n)
                                    if !sub.isEmpty {
                                        Text(sub).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                    }
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 40)
                            .background(RoundedRectangle(cornerRadius: 6).fill(i == highlighted ? Color.accentColor.opacity(0.2) : .clear))
                            .contentShape(Rectangle())
                            // A folder is shown in the tree; a connection opens.
                            .onTapGesture(count: 2) { if !n.isFolder { model.open(n.id) } }
                            .onTapGesture { highlighted = i; model.reveal(n.id) }
                        }
                    }
                }
                .frame(maxWidth: 520, maxHeight: 360)
            }
        }
    }

    /// "host — Folder / Subfolder" under a result's name.
    private func subtitle(_ n: Node) -> String {
        let path = Tree.ancestry(model.nodes, of: n.id).dropLast().map(\.name).joined(separator: " / ")
        let host = n.isFolder ? "" : n.host
        if host.isEmpty { return path }
        return path.isEmpty ? host : "\(host) — \(path)"
    }

    /// "48 connections  ·  RDP 30  ·  SSH 10  ·  SFTP 5  ·  FTP 3" (no folders; types without
    /// any are left out) — the same line as the empty page when Home is off.
    private var totals: some View {
        Text(L.connectionStats(model.nodes)).foregroundStyle(.secondary)
    }

    private var statusLine: some View {
        let updates = Updates.shared
        let vpn = VpnController.shared
        return HStack(spacing: 14) {
            if let latest = updates.available {
                Button(L.t("home.updateAvailable", latest.version)) { Task { await updates.askDownload(latest) } }
                    .buttonStyle(.link)
            } else {
                Text(L.t("home.version", model.version))
            }
            if model.backupError != nil {
                // A failed backup: a click opens Settings.
                Button(backupText) { openSettings() }
                    .buttonStyle(.link)
                    .foregroundStyle(.red)
            } else {
                Text(backupText)
            }
            // VPN only when some folder or connection uses one.
            if usesVpn {
                Text(vpn.connected.isEmpty ? L.t("home.vpnOff") : "VPN: " + L.t("home.vpnOn", vpn.connected.map(\.vpnShown).joined(separator: ", ")))
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
    }

    private var usesVpn: Bool {
        model.nodes.contains { n in n.isFolder ? (n.vpn?.isEmpty == false) : (n.vpnMode == .custom && n.vpn?.isEmpty == false) }
    }

    private var backupText: String {
        if let e = model.backupError { return L.t("home.backupFailed", e) }
        if !model.settings.bool("backupEnabled") { return L.t("home.backupOff") }
        guard let last = model.store.listBackups().first else { return L.t("home.backupNone") }
        let time = last.time.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(last.time) { return L.t("home.backupAt", L.t("home.today", time)) }
        if Calendar.current.isDateInYesterday(last.time) { return L.t("home.backupAt", L.t("home.yesterday", time)) }
        return L.t("home.backupAt", last.time.formatted(date: .abbreviated, time: .shortened))
    }
}

/// One stack at the bottom right: toasts on top, file transfer cards below.
struct NotificationStack: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(model.toasts) { t in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 8) {
                        Text(t.text)
                            .font(.system(size: 12, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                        // A notice that stays until it is closed (as the file cards' cross).
                        if t.sticky {
                            if t.bar != nil { Spacer(minLength: 4) }
                            Button { model.dismiss(toast: t.id) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                                .buttonStyle(.borderless)
                                .help(L.t("common.close"))
                        }
                    }
                    // The same bar as the file transfer cards (the app's update, 0.94).
                    switch t.bar {
                    case .fraction(let f)?: ProgressView(value: min(max(f, 0), 1)).controlSize(.small)
                    case .busy?: ProgressView().progressViewStyle(.linear).controlSize(.small)
                    case nil: EmptyView()
                    }
                }
                    .frame(width: t.bar == nil ? nil : 276, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(DialogColors.notice, in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(t.tone == .error ? Color.red.opacity(0.6) : Color.primary.opacity(0.08)))
                    .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
            TransferCards()
            ClipCards()
        }
        .animation(.easeOut(duration: 0.18), value: model.toasts)
        .animation(.easeOut(duration: 0.18), value: RdpClipboard.shared.cards)
        .frame(maxWidth: 360, alignment: .trailing)
    }
}
#endif
