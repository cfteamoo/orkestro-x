#if os(macOS)
import AppKit
import Observation
import OrkestroCore
import SwiftUI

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

    /// Small sets don't get a card (they finish before it could be read).
    static let cardMinimum: Int64 = 1024 * 1024

    var cards: [Card] {
        running.values
            .filter { $0.info.state == .running && $0.info.total >= Self.cardMinimum && $0.info.purpose == .normal }
            .sorted { ($0.info.startedAt ?? .distantPast) < ($1.info.startedAt ?? .distantPast) }
    }

    func update(_ info: TransferInfo, session: String) {
        if info.finished {
            finish(info.id)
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

    /// One bar on the Dock icon for everything that is moving.
    private func updateDock() {
        let active = running.values.map(\.info).filter { $0.state == .running && $0.total > 0 }
        let total = active.reduce(Int64(0)) { $0 + $1.total }
        let done = active.reduce(Int64(0)) { $0 + min($1.done, $1.total) }
        dock.fraction = total > 0 ? Double(done) / Double(total) : nil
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
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
    }
}
#endif
