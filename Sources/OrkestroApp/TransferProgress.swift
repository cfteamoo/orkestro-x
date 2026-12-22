#if os(macOS)
import AppKit
import Observation
import OrkestroCore
import SwiftUI
import UserNotifications

/// Progress of file transfers outside the tab: the Dock icon, the file in Finder, and the cards
/// in the notification stack (for transfers of 1 MB or more).
@MainActor
@Observable
final class TransferProgress {
    static let shared = TransferProgress()

    struct Card: Identifiable, Equatable {
        var info: TransferInfo
        var session: String
        var id: UUID { info.id }
    }

    /// Running transfers by id (all file tabs).
    private(set) var running: [UUID: Card] = [:]
    @ObservationIgnored private var finder: [UUID: Progress] = [:]
    @ObservationIgnored private let dock = DockProgressView()
    /// RDP clipboard file copies and the app's update download (key → bytes), for the Dock bar too.
    @ObservationIgnored private var clip: [String: (done: Int64, total: Int64)] = [:]
    /// Names of file-tab downloads finished since the last notice.
    @ObservationIgnored private var downloadedNames: [String] = []

    /// Settings → Notifications: file tab cards for any size, from 1 MB (small ones finish before
    /// they could be read), or none.
    static let cardMinimum: Int64 = 1024 * 1024

    var cards: [Card] {
        let mode = AppModel.shared.settings.string("notifyFileCards")
        guard mode != "off" else { return [] }
        let minimum: Int64 = mode == "any" ? 0 : Self.cardMinimum
        return running.values
            .filter { $0.info.state == .running && $0.info.total >= minimum && $0.info.purpose == .normal }
            .sorted { ($0.info.startedAt ?? .distantPast) < ($1.info.startedAt ?? .distantPast) }
    }

    func update(_ info: TransferInfo, session: String) {
        if info.finished {
            if info.state == .done && info.direction == .down && info.purpose == .normal { downloadedNames.append(info.name) }
            finish(info.id)
            // Everything downloaded: one notice (when Orkestro is in the background).
            let downloading = running.values.contains { $0.info.direction == .down && $0.info.purpose == .normal }
            if !downloading && !downloadedNames.isEmpty {
                let names = downloadedNames
                downloadedNames = []
                Self.notifyDownloaded(names.count == 1 ? names[0] : L.filesCount(names.count))
            }
            return
        }
        running[info.id] = Card(info: info, session: session)
        publishFinder(info)
        updateDock()
    }

    func finish(_ id: UUID) {
        running[id] = nil
        if let p = finder.removeValue(forKey: id) {
            p.completedUnitCount = p.totalUnitCount
            p.unpublish()
        }
        updateDock()
    }

    func cancel(_ card: Card) {
        Sessions.shared.files[card.session]?.cancel(card.id)
    }

    /// A download shows its progress on the file (or folder) in Finder.
    private func publishFinder(_ info: TransferInfo) {
        guard info.direction == .down, info.purpose == .normal, let url = info.local, info.total > 0 else { return }
        let p: Progress
        if let existing = finder[info.id] {
            p = existing
        } else {
            p = Progress(totalUnitCount: info.total)
            p.kind = .file
            p.fileOperationKind = .downloading
            p.fileURL = url
            p.isCancellable = true
            let id = info.id
            p.cancellationHandler = {
                Task { @MainActor in
                    if let card = TransferProgress.shared.running[id] { TransferProgress.shared.cancel(card) }
                }
            }
            p.publish()
            finder[info.id] = p
        }
        p.totalUnitCount = max(info.total, 1)
        p.completedUnitCount = min(info.done, info.total)
    }

    /// An RDP clipboard copy moving (or finished: nil).
    func clipProgress(_ key: String, done: Int64, total: Int64) {
        clip[key] = total > 0 && done < total ? (done, total) : nil
        updateDock()
    }

    func clipFinished(_ key: String) {
        guard clip.removeValue(forKey: key) != nil else { return }
        updateDock()
    }

    /// The app's own update downloading (0.94): on the same Dock bar. nil total = the size is
    /// not known (no bar for it); nil = finished.
    func appUpdate(done: Int64, total: Int64?) {
        if let total, total > 0 { clipProgress("app-update", done: done, total: total) } else { clipFinished("app-update") }
    }

    /// A system notice "Download finished" — only while Orkestro is not the front app.
    static func notifyDownloaded(_ what: String, detail: String? = nil) {
        guard !NSApp.isActive, AppModel.shared.settings.bool("notifyDone") else { return }
        systemNotice(L.t("notify.downloaded"), detail.map { "\(what). \($0)" } ?? what)
    }

    /// A notice of macOS. `id`: a later one with the same id takes the place of the earlier.
    static func systemNotice(_ title: String, _ body: String, id: String = UUID().uuidString) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }

    /// One bar on the Dock icon for everything that is moving (file tabs and RDP copies).
    private func updateDock() {
        let active = running.values.map(\.info).filter { $0.state == .running && $0.total > 0 }
        let total = active.reduce(Int64(0)) { $0 + $1.total } + clip.values.reduce(Int64(0)) { $0 + $1.total }
        let done = active.reduce(Int64(0)) { $0 + min($1.done, $1.total) } + clip.values.reduce(Int64(0)) { $0 + min($1.done, $1.total) }
        // Settings → Notifications can turn the Dock bar off.
        dock.fraction = total > 0 && AppModel.shared.settings.bool("notifyDock") ? Double(done) / Double(total) : nil
        let tile = NSApp.dockTile
        if dock.fraction != nil {
            if tile.contentView !== dock { tile.contentView = dock }
        } else if tile.contentView != nil {
            tile.contentView = nil
        }
        tile.display()
    }
}

/// The app icon with a progress bar under it (Dock tile).
final class DockProgressView: NSView {
    var fraction: Double?

    override func draw(_ dirtyRect: NSRect) {
        NSApp.applicationIconImage?.draw(in: bounds)
        guard let f = fraction else { return }
        let h = bounds.height * 0.1
        let bar = NSRect(x: bounds.width * 0.1, y: bounds.height * 0.08, width: bounds.width * 0.8, height: h)
        NSColor.black.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: bar, xRadius: h / 2, yRadius: h / 2).fill()
        var fill = bar.insetBy(dx: 1.5, dy: 1.5)
        fill.size.width = max(fill.height, fill.width * min(max(f, 0), 1))
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: fill, xRadius: fill.height / 2, yRadius: fill.height / 2).fill()
    }
}

/// Cards in the notification stack (bottom right): name, bar, cancel.
struct TransferCards: View {
    var body: some View {
        ForEach(TransferProgress.shared.cards) { card in
            TransferCardView(card: card)
                .transition(.move(edge: .trailing).combined(with: .opacity))
        }
    }
}

struct TransferCardView: View {
    let card: TransferProgress.Card

    var body: some View {
        let i = card.info
        let frac = i.total > 0 ? Double(min(i.done, i.total)) / Double(i.total) : 0
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: i.direction == .up ? "arrow.up.circle" : "arrow.down.circle")
                    .foregroundStyle(.secondary)
                Text(L.t(i.direction == .up ? "files.uploading" : "files.downloading", i.name))
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Button {
                    TransferProgress.shared.cancel(card)
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(L.t("fileTab.cancel"))
            }
            ProgressView(value: frac).controlSize(.small)
            Text(L.t("files.progress", L.bytes(i.done), L.bytes(i.total)))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(width: 300)
        .background(DialogColors.notice, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
    }
}
#endif
