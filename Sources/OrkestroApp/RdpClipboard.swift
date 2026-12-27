#if os(macOS)
import AppKit
import Observation
import OrkestroCore
import SwiftUI

/// Clipboard between the Mac and RDP sessions: text, files and images (Orkestro's clipboard.ts).
///
/// While sessions are connected the Mac clipboard is checked twice a second. Only the server of
/// the active tab is told what is on it: a server in a background tab never sees what is copied
/// on the Mac or on another server. What one server copies goes to the Mac; the next tab that is
/// shown gets it then (copy on one server, switch, paste on the other), never the server it
/// came from.
/// One kind goes to a server, in this order: files copied in Finder, text, an image.
/// The helper is in a sandbox and reads files only from the clipboard folder (`tempRoot`), so
/// files copied in Finder are put there first (`ClipboardStage`: a clone on the Mac's disk) and
/// the helper gets those paths. The copies go when the clipboard holds something else.
/// Files from a server: sets up to the size set in Settings → Notifications (10 MB at first) are
/// downloaded at once into a temporary folder and put on the Mac clipboard; larger ones wait for
/// Download on a card. That card goes by itself after `offerSeconds` (not counting while the
/// pointer is over it), and sooner when it is no longer what was copied last — the same server
/// copied something else, or something was copied on the Mac (1.2-beta1; it stayed until a
/// button was pressed). Whether copies get a card at all, and from what size, is set there too.
/// Copies also move the Dock bar.
/// A password copied in Orkestro is taken back from a server when its tab is left or the Mac
/// clipboard is cleared.
@MainActor
@Observable
final class RdpClipboard {
    static let shared = RdpClipboard()

    static let quietLimit: Int64 = 1024 * 1024
    /// The Download card's life with no button pressed (the owner's choice, 1.2-beta1).
    static let offerSeconds = 10.0
    static let maxImageBytes = 30 * 1024 * 1024

    struct Card: Identifiable, Equatable {
        enum Kind: Equatable { case offer, progress, done, error }
        let id: String // session id
        var kind: Kind
        var upload = false
        var label: String
        var done: Int64 = 0
        var total: Int64 = 0
        var detail: String = ""
        var started = Date()
    }

    private(set) var cards: [Card] = []
    /// The card the pointer is over (ClipCards tells): its countdown waits.
    @ObservationIgnored var hoveredCard: String?
    /// Per session: the countdown of its Download card now; another value stops an older one.
    @ObservationIgnored private var offerCountdowns: [String: UUID] = [:]

    @ObservationIgnored private var sessions: [String: WeakSession] = [:]
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastCount = NSPasteboard.general.changeCount
    /// Change counts of our own writes (not sent back).
    @ObservationIgnored private var ownCounts = Set<Int>()
    /// The session a copied password was given to (only that one).
    @ObservationIgnored private var secretSession: String?
    /// PNG of the image on the Mac clipboard, once a server has asked for it, and the clipboard's
    /// change count it belongs to.
    @ObservationIgnored private var localImage: (count: Int, png: Data)?
    /// Pictures are decoded and encoded here, one after another: a large one takes a good part of
    /// a second, and the window stood still for it (up to 1.2-beta5).
    private let imageWork = DispatchQueue(label: "com.cfteamoo.orkestro.clipboard-images", qos: .userInitiated)
    /// Counts what the servers copied (text and images): the last one wins.
    @ObservationIgnored private var arrivals = 0
    /// Server file sets waiting: session → (label, bytes, quiet).
    @ObservationIgnored private var offers: [String: (label: String, roots: [String], bytes: Int64, quiet: Bool, dir: URL?)] = [:]
    /// The list each server last announced, while it is being fetched.
    @ObservationIgnored private var pendingList: [String: String] = [:]
    /// Per server: the set already downloaded and the Mac clipboard count it was written with.
    /// The same set announced again while it is still on the clipboard is not fetched twice
    /// (Windows announces its clipboard again, e.g. when its tab is shown again).
    @ObservationIgnored private var downloadedSet: [String: (list: String, count: Int)] = [:]
    /// Files a server announced while others of its files are being downloaded: they come after those.
    @ObservationIgnored private var laterLists: [String: String] = [:]
    /// Mac → server: label of the files offered.
    @ObservationIgnored private var localLabel = ""
    /// The session that put the current content on the Mac clipboard, and the clipboard's change
    /// count then (it is not offered its own copy back).
    @ObservationIgnored private var fromServer: (id: String, count: Int)?
    /// Per session: the change count of the Mac clipboard it was last told about.
    @ObservationIgnored private var offered: [String: Int] = [:]
    /// The copies of the files on the Mac clipboard made for the helpers: the clipboard's change
    /// count they belong to, their folder and the paths the helpers get.
    @ObservationIgnored private var staged: (count: Int, dir: URL?, paths: [String])?
    /// Copies being made now: for which change count, and the sessions that wait for them.
    @ObservationIgnored private var staging: (count: Int, waiting: Set<String>, toast: UUID?)?
    /// Folders of earlier copies, removed once no server is pasting from them.
    @ObservationIgnored private var oldStages: [URL] = []
    /// Sessions whose server is pulling files from the Mac right now.
    @ObservationIgnored private var uploading = Set<String>()

    final class WeakSession {
        weak var s: RdpSession?
        init(_ s: RdpSession) { self.s = s }
    }

    private var live: [RdpSession] {
        sessions.values.compactMap(\.s).filter { $0.ready && $0.display.clipboard }
    }

    /// The connected session of the tab on screen, if it is an RDP one with the clipboard on.
    private var active: RdpSession? {
        let id = AppModel.shared.activeTabId
        return live.first { $0.state.id == id }
    }

    static var tempRoot: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Orkestro Clipboard", isDirectory: true)
    }

    // MARK: sessions

    func sessionReady(_ s: RdpSession) {
        sessions[s.state.id] = WeakSession(s)
        if timer == nil {
            lastCount = NSPasteboard.general.changeCount
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
                MainActor.assumeIsolated { RdpClipboard.shared.check() }
            }
        }
        // What is on the Mac clipboard now is offered to the new session, if its tab is on screen.
        offerToActive()
    }

    /// Another tab is on screen (MainView tells): its server learns what is on the Mac clipboard
    /// now. Sent at once, so that a paste right after the switch finds it.
    func tabActivated(_ id: String) {
        // A password given to the tab that was left is taken back from it.
        if let old = secretSession, old != id, let s = sessions[old]?.s {
            if let m = RdpProtocol.clipboard("") { s.send(m) }
            offered[old] = nil
            secretSession = nil
        }
        offerToActive()
    }

    /// Tell the active tab's server what is on the Mac clipboard, unless it knows already or
    /// the content is its own.
    private func offerToActive() {
        guard let s = active else { return }
        let count = NSPasteboard.general.changeCount
        if offered[s.state.id] == count { return }
        offered[s.state.id] = count
        if let f = fromServer, f.id == s.state.id, f.count == count { return }
        offerCurrent(to: [s])
    }

    func sessionGone(_ s: RdpSession) {
        sessions[s.state.id] = nil
        offers[s.state.id] = nil
        pendingList[s.state.id] = nil
        laterLists[s.state.id] = nil
        downloadedSet[s.state.id] = nil
        offered[s.state.id] = nil
        uploading.remove(s.state.id)
        staging?.waiting.remove(s.state.id)
        clearDock(s.state.id)
        cards.removeAll { $0.id == s.state.id && $0.kind != .error }
        if secretSession == s.state.id { secretSession = nil }
        if sessions.isEmpty {
            timer?.invalidate()
            timer = nil
            // No server is left to paste: the copies made for them go.
            if let d = staged?.dir { oldStages.append(d) }
            staged = nil
        }
        removeOldStages()
    }

    // MARK: Mac → servers

    /// Remove the copies of earlier clipboard contents, unless a server is still pasting.
    private func removeOldStages() {
        guard !oldStages.isEmpty, uploading.isEmpty else { return }
        let dirs = oldStages
        oldStages = []
        DispatchQueue.global(qos: .utility).async {
            for d in dirs { try? FileManager.default.removeItem(at: d) }
        }
    }

    /// Files copied on the Mac: the helpers read them from the clipboard folder only, so copies
    /// are made there first (off the main thread; a clone on the Mac's own disk is made at
    /// once), then the sessions get the paths of the copies.
    private func offerFiles(_ urls: [URL], to targets: [RdpSession], count: Int) {
        if let st = staged, st.count == count {
            if !st.paths.isEmpty { for s in targets { s.send(RdpProtocol.filesLocal(st.paths)) } }
            return
        }
        if staging?.count == count {
            for s in targets { staging?.waiting.insert(s.state.id) }
            return
        }
        if let d = staged?.dir { oldStages.append(d) }
        staged = nil
        if let t = staging?.toast { AppModel.shared.dismiss(toast: t) }
        staging = (count, Set(targets.map(\.state.id)), nil)
        let root = Self.tempRoot
        DispatchQueue.global(qos: .userInitiated).async {
            let result = ClipboardStage.stage(urls, in: root)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { RdpClipboard.shared.stageDone(result, count: count) }
            }
        }
        // Copies from another disk take time: say so if they are not there in a moment.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            MainActor.assumeIsolated {
                let me = RdpClipboard.shared
                guard me.staging?.count == count, me.staging?.toast == nil else { return }
                me.staging?.toast = AppModel.shared.toast(L.t("files.preparing"), sticky: true)
            }
        }
    }

    private func stageDone(_ result: ClipboardStage.Result, count: Int) {
        guard let st = staging, st.count == count else {
            // The clipboard has changed meanwhile: these copies are not needed.
            if let d = result.dir { oldStages.append(d) }
            removeOldStages()
            return
        }
        staging = nil
        if let t = st.toast { AppModel.shared.dismiss(toast: t) }
        guard NSPasteboard.general.changeCount == count else {
            if let d = result.dir { oldStages.append(d) }
            removeOldStages()
            return
        }
        staged = (count, result.dir, result.paths)
        guard !result.paths.isEmpty else { return }
        for s in live where st.waiting.contains(s.state.id) && offered[s.state.id] == count {
            s.send(RdpProtocol.filesLocal(result.paths))
        }
    }

    private func check() {
        let pb = NSPasteboard.general
        removeOldStages()
        guard pb.changeCount != lastCount else { return }
        lastCount = pb.changeCount
        // Copies made for the helpers belong to what was on the clipboard before.
        if let st = staged, st.count != pb.changeCount {
            if let d = st.dir { oldStages.append(d) }
            staged = nil
        }
        if ownCounts.remove(pb.changeCount) != nil { return }
        // Something was copied on the Mac: a server's set waiting for Download is no longer what
        // was copied last.
        for id in waitingOffers() { dismiss(id) }
        laterLists = [:]
        offerToActive()
    }

    /// Sessions whose Download card waits for a button (not those already downloading).
    private func waitingOffers() -> [String] {
        cards.filter { $0.kind == .offer && offers[$0.id]?.dir == nil }.map(\.id)
    }

    /// The server copied something else: its Download card goes.
    private func dropWaitingOffer(of s: RdpSession) {
        laterLists[s.state.id] = nil
        if waitingOffers().contains(s.state.id) { dismiss(s.state.id) }
    }

    private func offerCurrent(to targets: [RdpSession]) {
        guard !targets.isEmpty else { return }
        let pb = NSPasteboard.general
        if localImage?.count != pb.changeCount { localImage = nil }
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            localLabel = urls.count == 1 ? urls[0].lastPathComponent : L.filesCount(urls.count)
            offerFiles(urls, to: targets, count: pb.changeCount)
            return
        }
        if let text = pb.string(forType: .string) {
            let concealed = pb.types?.contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) ?? false
            if concealed {
                // A password: only the session of the active tab gets it.
                let active = AppModel.shared.activeTabId
                if let s = targets.first(where: { $0.state.id == active }), let m = RdpProtocol.clipboard(text) {
                    s.send(m)
                    secretSession = s.state.id
                }
                return
            }
            if let m = RdpProtocol.clipboard(text) { for s in targets { s.send(m) } }
            return
        }
        // The server is only told that there is a picture; it is made ready when somebody pastes it.
        if NSImage.canInit(with: pb) {
            for s in targets { s.send(RdpProtocol.imageOffer()) }
            return
        }
        // Cleared: a password given to one session is taken back.
        if let id = secretSession, let s = sessions[id]?.s {
            if let m = RdpProtocol.clipboard("") { s.send(m) }
            secretSession = nil
        }
    }

    // MARK: servers → Mac

    /// Put what `source` copied on the Mac clipboard. The other servers are not told now: each
    /// learns of it when its tab is shown.
    private func write(from source: RdpSession, _ fill: (NSPasteboard) -> Void) {
        let pb = NSPasteboard.general
        pb.clearContents()
        fill(pb)
        ownCounts.insert(pb.changeCount)
        lastCount = pb.changeCount
        fromServer = (source.state.id, pb.changeCount)
        offered[source.state.id] = pb.changeCount
    }

    func serverText(_ text: String, from source: RdpSession) {
        guard source.display.clipboard else { return }
        dropWaitingOffer(of: source)
        arrivals += 1
        write(from: source) { $0.setString(text, forType: .string) }
        localImage = nil
        // Copied in a background tab (a script running there, say) while another RDP tab is on
        // screen: that one is told, as for anything else that lands on the Mac clipboard.
        offerToActive()
    }

    func serverImage(_ data: Data, dib: Bool, from source: RdpSession) {
        guard source.display.clipboard else { return }
        dropWaitingOffer(of: source)
        arrivals += 1
        let mine = arrivals
        let before = NSPasteboard.general.changeCount
        imageWork.async {
            let png = dib ? Self.pngFromDib(data) : data
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let me = RdpClipboard.shared
                    // Copied since then, on a server or on the Mac: this one is not the last.
                    guard me.arrivals == mine, NSPasteboard.general.changeCount == before else { return }
                    me.putImage(png, from: source)
                }
            }
        }
    }

    private func putImage(_ png: Data?, from source: RdpSession) {
        guard let png else {
            show(Card(id: source.state.id, kind: .error, label: "", detail: L.t("files.errors.image-unreadable")), image: true)
            return
        }
        write(from: source) { $0.setData(png, forType: .png) }
        localImage = (NSPasteboard.general.changeCount, png)
        offerToActive()
    }

    /// The server pastes the picture. The answers go in the order of the requests (one queue).
    func imageRequested(dib: Bool, by s: RdpSession) {
        // The picture this server was told about — not one copied since, which is not for a server
        // in a background tab.
        let told = offered[s.state.id]
        let count = NSPasteboard.general.changeCount
        let ready = localImage?.count == told ? localImage?.png : nil
        let raw = ready == nil && told == count ? Self.rawImage(.general) : nil
        let limit = Self.maxImageBytes
        imageWork.async {
            let png = ready ?? raw.flatMap { Self.png($0) }
            let out = dib ? png.flatMap { Self.dib(fromPng: $0) } : png
            let tooLarge = (out?.count ?? 0) > limit
            let answer = RdpProtocol.imageData(tooLarge ? nil : out)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if ready == nil, let png, NSPasteboard.general.changeCount == count {
                        RdpClipboard.shared.localImage = (count, png)
                    }
                    if tooLarge {
                        RdpClipboard.shared.show(Card(id: s.state.id, kind: .error, label: "", detail: L.t("files.errors.image-too-large")),
                                                 image: true)
                    }
                    s.send(answer)
                }
            }
        }
    }

    // MARK: files

    struct RemoteFile {
        var dir: Bool
        var size: Int64
        var path: String
    }

    static func parseFiles(_ text: String) -> [RemoteFile] {
        text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, parts[0] == "0" || parts[0] == "1", !parts[2].isEmpty else { return nil }
            return RemoteFile(dir: parts[0] == "1", size: Int64(parts[1]) ?? 0, path: String(parts[2]))
        }
    }

    /// Settings → Notifications: cards for any size, from 1 MB, or none.
    static func quiet(_ bytes: Int64) -> Bool {
        switch AppModel.shared.settings.string("notifyRdpCards") {
        case "off": return true
        case "mb": return bytes <= quietLimit
        default: return false
        }
    }

    /// Settings → Notifications: sets up to this size are fetched at once (0 = always ask).
    static var autoLimit: Int64 { Int64(max(0, AppModel.shared.settings.int("rdpAutoDownloadMb"))) * 1024 * 1024 }

    func serverFiles(_ list: String, from s: RdpSession) {
        let files = Self.parseFiles(list)
        guard !files.isEmpty else { return }
        // The download goes on whatever is copied meanwhile (the helper keeps its files). The same
        // files announced again are the ones on their way.
        if downloading(s.state.id) {
            laterLists[s.state.id] = list == pendingList[s.state.id] ? nil : list
            return
        }
        if let d = downloadedSet[s.state.id], d.list == list, d.count == NSPasteboard.general.changeCount {
            s.send(RdpProtocol.filesDismiss())
            return
        }
        pendingList[s.state.id] = list
        var roots: [String] = []
        var count = 0
        var bytes: Int64 = 0
        for f in files {
            let root = String(f.path.split(separator: "/").first ?? "")
            if !roots.contains(root) { roots.append(root) }
            if !f.dir {
                count += 1
                // Sizes are the server's word: a sum that can't overflow, negative ones count as 0.
                bytes = bytes.addingClamped(max(0, f.size))
            }
        }
        let label = roots.count == 1 ? roots[0] : L.filesCount(count)
        let quiet = Self.quiet(bytes)
        offers[s.state.id] = (label, roots, bytes, quiet, nil)
        if Self.autoLimit > 0 && bytes <= Self.autoLimit {
            download(s.state.id)
        } else {
            // The Download card shows whatever the card setting: without it the set can't be fetched.
            show(Card(id: s.state.id, kind: .offer, label: label,
                      detail: Self.autoLimit > 0 ? L.t("files.bigSet", L.bytes(bytes), L.bytes(Self.autoLimit)) : L.bytes(bytes)))
        }
    }

    private func downloading(_ id: String) -> Bool { offers[id]?.dir != nil }

    /// A download is over: the files copied on that server meanwhile are next.
    private func takeLater(_ s: RdpSession) {
        if let list = laterLists.removeValue(forKey: s.state.id) { serverFiles(list, from: s) }
    }

    func download(_ sessionId: String) {
        guard let s = sessions[sessionId]?.s, var o = offers[sessionId] else { return }
        let dir = Self.tempRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            show(Card(id: sessionId, kind: .error, label: o.label, detail: L.t("files.errors.temp-folder")))
            return
        }
        o.dir = dir
        offers[sessionId] = o
        offerCountdowns[sessionId] = nil
        // The card turns into the download's at once, so its countdown can't take it.
        if cards.contains(where: { $0.id == sessionId && $0.kind == .offer }) {
            show(Card(id: sessionId, kind: .progress, label: o.label, total: o.bytes))
        }
        s.send(RdpProtocol.filesDownload(into: dir.path))
    }

    func dismiss(_ sessionId: String) {
        sessions[sessionId]?.s?.send(RdpProtocol.filesDismiss())
        offers[sessionId] = nil
        offerCountdowns[sessionId] = nil
        if hoveredCard == sessionId { hoveredCard = nil }
        clearDock(sessionId)
        cards.removeAll { $0.id == sessionId }
        if let s = sessions[sessionId]?.s { takeLater(s) }
    }

    private func clearDock(_ id: String) {
        TransferProgress.shared.clipFinished(id + ".down")
        TransferProgress.shared.clipFinished(id + ".up")
    }

    func progress(_ s: RdpSession, upload: Bool, index: Int, count: Int, done: Int64, total: Int64) {
        let id = s.state.id
        let label = upload ? localLabel : (offers[id]?.label ?? "")
        TransferProgress.shared.clipProgress(id + (upload ? ".up" : ".down"), done: done, total: total)
        if upload {
            if done < total { uploading.insert(id) } else { uploading.remove(id) }
        }
        let shown = cards.first { $0.id == id && $0.kind == .progress && $0.upload == upload }
        // No card for a set of this size (Settings → Notifications) — but one that is on screen
        // because Download was pressed on it goes on (up to 1.2-beta2 it stayed at 0 %).
        if shown == nil, Self.quiet(total) { return }
        if var c = shown {
            c.done = done
            c.total = total
            show(c)
        } else {
            show(Card(id: id, kind: .progress, upload: upload, label: label, done: done, total: total))
        }
        if upload && done >= total && total > 0 {
            show(Card(id: id, kind: .done, upload: true, label: label, detail: L.bytes(total)))
        }
    }

    /// The server's files are in `folder`: put them on the Mac clipboard, ready for Finder, and
    /// offer them to the other sessions (they pull the files from the Mac when pasting).
    func filesDownloaded(_ folder: String, by s: RdpSession) {
        let id = s.state.id
        defer { takeLater(s) }
        let o = offers.removeValue(forKey: id)
        TransferProgress.shared.clipFinished(id + ".down")
        let dir = URL(fileURLWithPath: folder, isDirectory: true)
        let present = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
        let wanted = o?.roots.filter(present.contains) ?? []
        let names = wanted.isEmpty ? present : wanted
        let urls = names.map { dir.appendingPathComponent($0) }
        guard !urls.isEmpty else {
            show(Card(id: id, kind: .error, label: o?.label ?? "", detail: L.t("files.errors.not-downloaded")))
            return
        }
        write(from: s) { $0.writeObjects(urls.map { $0 as NSURL }) }
        if let list = pendingList.removeValue(forKey: id) { downloadedSet[id] = (list, NSPasteboard.general.changeCount) }
        offerToActive()
        if o?.quiet == true {
            cards.removeAll { $0.id == id }
        } else {
            show(Card(id: id, kind: .done, label: o?.label ?? "", detail: L.t("files.pasteInFinder")))
            TransferProgress.notifyDownloaded(o?.label ?? urls[0].lastPathComponent, detail: L.t("files.pasteInFinder"))
        }
    }

    func filesFailed(_ code: String, in s: RdpSession) {
        // Not a failed transfer: the Mac's copied set was too big, the server has its start only.
        uploading.remove(s.state.id)
        if code == "too-many-files" {
            AppModel.shared.toast(L.t("files.errors.too-many-files"), tone: .error)
            return
        }
        let key = "files.errors.\(code)"
        let text = L.t(key) == key ? code : L.t(key)
        // About something copied on the server while files are on their way: those still come.
        let aside = code.hasPrefix("image-") || code == "list-unreadable"
        show(Card(id: s.state.id, kind: .error, label: aside ? "" : offers[s.state.id]?.label ?? "", detail: text), image: code.hasPrefix("image-"))
        if aside && downloading(s.state.id) { return }
        offers[s.state.id] = nil
        clearDock(s.state.id)
        takeLater(s)
    }

    // MARK: cards

    @ObservationIgnored private var imageErrors = Set<String>()

    private func show(_ c: Card, image: Bool = false) {
        var card = c
        if image { imageErrors.insert(c.id) } else { imageErrors.remove(c.id) }
        if let i = cards.firstIndex(where: { $0.id == c.id }) {
            if cards[i].kind == card.kind { card.started = cards[i].started }
            cards[i] = card
        } else {
            // A card that went away under the pointer never said that the pointer left it: a new
            // one starts afresh, or its countdown would wait for good.
            if hoveredCard == card.id { hoveredCard = nil }
            cards.append(card)
        }
        // A Download card goes by itself, as "Not needed", after `offerSeconds` that the pointer
        // was not over it. A new card for the same session starts its own countdown.
        if card.kind == .offer {
            let token = UUID()
            offerCountdowns[card.id] = token
            let id = card.id
            Task { @MainActor in
                var left = Self.offerSeconds
                while left > 0 {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard self.offerCountdowns[id] == token,
                          self.cards.contains(where: { $0.id == id && $0.kind == .offer }) else { return }
                    if self.hoveredCard != id { left -= 0.25 }
                }
                self.dismiss(id)
            }
        }
        // Results go away by themselves.
        if card.kind == .done || card.kind == .error {
            let shown = card
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(shown.kind == .done ? 6 : 10))
                if let i = self.cards.firstIndex(where: { $0.id == shown.id }), self.cards[i] == shown { self.cards.remove(at: i) }
            }
        }
    }

    func title(_ c: Card) -> String {
        switch c.kind {
        case .offer: return L.t("files.copiedOnServer", c.label)
        case .progress: return L.t(c.upload ? "files.uploading" : "files.downloading", c.label)
        case .done: return c.upload ? L.t("files.sent", c.label) : L.t("files.downloaded", c.label)
        case .error: return imageErrors.contains(c.id) ? L.t("files.imageFailed") : L.t("files.failed")
        }
    }

    func close(_ c: Card) { cards.removeAll { $0.id == c.id } }

    // MARK: images

    /// A picture as it is on the clipboard: PNG, or something that has to be made one.
    struct RawImage: Sendable {
        var data: Data
        var isPng: Bool
    }

    /// Taken from the clipboard as it is; nothing is decoded here (but for the rare kinds that are
    /// neither PNG nor TIFF, a PDF say: macOS draws those).
    private static func rawImage(_ pb: NSPasteboard) -> RawImage? {
        if let d = pb.data(forType: .png) { return RawImage(data: d, isPng: true) }
        if let d = pb.data(forType: .tiff) { return RawImage(data: d, isPng: false) }
        return NSImage(pasteboard: pb)?.tiffRepresentation.map { RawImage(data: $0, isPng: false) }
    }

    nonisolated static func png(_ raw: RawImage) -> Data? {
        if raw.isPng { return raw.data }
        return NSBitmapImageRep(data: raw.data)?.representation(using: .png, properties: [:])
    }

    /// A Windows DIB (BITMAPINFOHEADER + pixels) → PNG: a BMP file is a DIB with a 14-byte header.
    nonisolated static func pngFromDib(_ dib: Data) -> Data? {
        // The header is the server's: sizes are checked before they are used (a header size or a
        // colour count made up to overflow the 32-bit fields below would stop the app).
        guard dib.count >= 40, dib.count <= 512 * 1024 * 1024 else { return nil }
        let b = [UInt8](dib.prefix(40))
        let headerSize = Int(b[0]) | Int(b[1]) << 8 | Int(b[2]) << 16 | Int(b[3]) << 24
        let bitCount = Int(b[14]) | Int(b[15]) << 8
        let compression = Int(b[16]) | Int(b[17]) << 8 | Int(b[18]) << 16 | Int(b[19]) << 24
        let colorsUsed = Int(b[32]) | Int(b[33]) << 8 | Int(b[34]) << 16 | Int(b[35]) << 24
        guard (40...124).contains(headerSize), (1...32).contains(bitCount), bitCount > 8 || colorsUsed <= 256 else { return nil }
        var palette = bitCount <= 8 ? (colorsUsed > 0 ? colorsUsed : 1 << bitCount) * 4 : 0
        if compression == 3 && headerSize == 40 { palette += 12 } // BI_BITFIELDS masks
        let offset = 14 + headerSize + palette
        guard offset <= dib.count else { return nil }
        let total = 14 + dib.count
        var file = Data([0x42, 0x4D])
        for v in [UInt32(total), 0, UInt32(offset)] {
            if v == 0 { file.append(contentsOf: [0, 0, 0, 0]) } else {
                file.append(contentsOf: [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24)])
            }
        }
        file.append(dib)
        guard let rep = NSBitmapImageRep(data: file) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    /// PNG → DIB for a server that asked for one (the BMP file without its 14-byte header).
    nonisolated static func dib(fromPng png: Data) -> Data? {
        guard let rep = NSBitmapImageRep(data: png), let bmp = rep.representation(using: .bmp, properties: [:]),
              bmp.count > 14 else { return nil }
        return bmp.subdata(in: (bmp.startIndex + 14)..<bmp.endIndex)
    }
}

/// Clipboard file cards of RDP sessions (in the notification stack).
struct ClipCards: View {
    var body: some View {
        let clip = RdpClipboard.shared
        ForEach(clip.cards) { c in
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    Text(clip.title(c)).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if !(c.kind == .progress && !c.upload) {
                        // On a Download card the cross is "Not needed".
                        Button { c.kind == .offer ? clip.dismiss(c.id) : clip.close(c) } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                        }
                        .buttonStyle(.borderless)
                    }
                }
                if c.kind == .progress {
                    ProgressView(value: c.total > 0 ? min(1, Double(c.done) / Double(c.total)) : 0).controlSize(.small)
                    let secs = max(0.5, Date().timeIntervalSince(c.started))
                    Text(L.t("files.progress", L.bytes(c.done), L.bytes(c.total)) + " · "
                         + L.t("files.perSecond", L.bytes(Int64(Double(c.done) / secs))))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                } else if !c.detail.isEmpty {
                    Text(c.detail).font(.system(size: 11)).foregroundStyle(c.kind == .error ? Color.red : Color.secondary)
                }
                if c.kind == .offer {
                    HStack {
                        Spacer()
                        Button(L.t("files.notNeeded")) { clip.dismiss(c.id) }
                        Button(L.t("common.download")) { clip.download(c.id) }.buttonStyle(.borderedProminent)
                    }
                } else if c.kind == .progress && !c.upload {
                    HStack {
                        Spacer()
                        Button(L.t("common.cancel")) { clip.dismiss(c.id) }
                    }
                }
            }
            .padding(10)
            .frame(width: 300)
            .background(DialogColors.notice, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(c.kind == .error ? Color.red.opacity(0.6) : Color.primary.opacity(0.08)))
            .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
            .onHover { inside in
                if inside { clip.hoveredCard = c.id } else if clip.hoveredCard == c.id { clip.hoveredCard = nil }
            }
        }
    }
}
#endif
