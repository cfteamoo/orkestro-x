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
            Spacer().frame(height: 40)
            AppIconView(size: 64)
            TextField(L.t("home.search"), text: $model.query)
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .frame(maxWidth: 480)
                .focused($searchFocused)
                .onSubmit {
                    if results.indices.contains(highlighted) { model.open(results[highlighted].id) }
                }
                .onKeyPress(.downArrow) { highlighted = min(highlighted + 1, max(results.count - 1, 0)); return .handled }
                .onKeyPress(.upArrow) { highlighted = max(highlighted - 1, 0); return .handled }
                .onChange(of: model.query) { highlighted = 0 }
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
                            HStack(spacing: 8) {
                                Image(systemName: symbol(for: n.kind)).frame(width: 18)
                                Text(n.name).lineLimit(1)
                                Spacer()
                                Text(n.isFolder ? "" : n.host).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(RoundedRectangle(cornerRadius: 6).fill(i == highlighted ? Color.accentColor.opacity(0.2) : .clear))
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { model.open(n.id) }
                            .onTapGesture { highlighted = i; model.reveal(n.id) }
                        }
                    }
                }
                .frame(maxWidth: 520, maxHeight: 360)
            }
        }
    }

    private var totals: some View {
        let connections = model.nodes.filter { !$0.isFolder }.count
        let folders = model.nodes.filter(\.isFolder).count
        return VStack(spacing: 6) {
            if model.nodes.isEmpty {
                Text(L.t("home.noConnections")).foregroundStyle(.secondary)
            } else {
                Text("\(L.t("home.total", connections)) · \(L.t("home.folders", folders))")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var statusLine: some View {
        let updates = Updates.shared
        let vpn = VpnController.shared
        return HStack(spacing: 14) {
            if let latest = updates.available {
                Button(L.t("home.updateAvailable", latest.version)) { updates.openDownload(latest) }
                    .buttonStyle(.link)
            } else {
                Text(L.t("home.version", model.version))
            }
            Text(backupText)
            Text(vpn.connected.isEmpty ? L.t("home.vpnOff") : "VPN: " + L.t("home.vpnOn", vpn.connected.joined(separator: ", ")))
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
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
                Text(t.text)
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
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
