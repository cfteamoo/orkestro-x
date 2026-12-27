#if os(macOS)
import AppKit
import Observation
import OrkestroCore
import SwiftUI

/// An RDP session: Orkestro's helper process (FreeRDP) ↔ the picture and input in the tab.
@MainActor
@Observable
final class RdpSession {
    let state: SessionState
    var showInfo = false
    /// Remote desktop size (pixels).
    private(set) var remoteSize = CGSize.zero
    /// "key=value" lines the helper reported (Connection Info).
    private(set) var info: [String: String] = [:]
    /// The server's first picture has arrived. Until then the tab keeps the connecting screen
    /// (the owner's choice, 0.79). Since 0.79 the helper sends only the server's own drawing
    /// as frames (no blank screen buffer), so the first frame is the server's.
    private(set) var hasPicture = false
    @ObservationIgnored private(set) var ready = false
    @ObservationIgnored private var helper: RdpHelperProcess?
    @ObservationIgnored private var waiter: CheckedContinuation<Void, Error>?
    @ObservationIgnored private var helperError: String?
    /// `helperError` is FreeRDP's own text (not one of our messages): say it in plain words.
    @ObservationIgnored private var helperErrorRaw = false
    /// The user did not accept the server's certificate.
    @ObservationIgnored private var declined = false
    /// Why the server closed the session, as the helper passed it on (RdpEndReason).
    @ObservationIgnored private var serverEnded: String?
    let canvas: RdpCanvasView
    /// The view size the last resize request was for.
    @ObservationIgnored private var lastRequest: RdpGeometry?
    @ObservationIgnored private var resizeTimer: Timer?
    @ObservationIgnored private var pauseTimer: Timer?

    init(state: SessionState) {
        self.state = state
        canvas = RdpCanvasView()
        canvas.session = self
    }

    var node: Node { AppModel.shared.node(state.node.id) ?? state.node }

    var display: RdpDisplay { RdpDisplay(node: node, settings: AppModel.shared.settings) }

    static var helperURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/orkestro-rdp-helper")
    }

    // MARK: connect

    func connect(_ creds: Credentials, quickFail: Bool) async throws {
        close()
        let n = node
        let model = AppModel.shared
        let d = display
        // The tab is laid out a moment after it opens: the view says when it has its real size
        // (1 s at most), so the server starts with a desktop that fills it (no bars, no jump
        // once connected).
        await canvas.waitForRealSize(timeout: 1)
        let scale = canvas.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let size = canvas.bounds.size.width >= 100 ? canvas.bounds.size : Self.estimatedTabSize()
        let g = RdpConfig.geometry(width: max(640, size.width), height: max(480, size.height), backingScale: scale, display: d)
        lastRequest = g
        let options = RdpConfig.helperOptions(
            gfx: RdpConfig.gfx(model.nodes, id: n.id, settings: model.settings),
            perf: RdpConfig.perf(n, settings: model.settings), geometry: g, display: d, retry: quickFail)
        guard FileManager.default.isExecutableFile(atPath: Self.helperURL.path) else {
            throw ConnectError(message: L.t("main.helperStartFailed", Self.helperURL.lastPathComponent))
        }
        let h = RdpHelperProcess()
        helper = h
        ready = false
        hasPicture = false
        helperError = nil
        helperErrorRaw = false
        declined = false
        serverEnded = nil
        // The cursors of the session before go with it: the new helper numbers its own from 1.
        canvas.dropCursors()
        info = [:]
        let tid = state.id
        h.onEvent = { [weak self, weak h] e in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let h { self?.handle(e, from: h) }
                }
            }
        }
        h.onExit = { [weak self, weak h] status, log in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let h { self?.exited(status, log: log, from: h, tab: tid) }
                }
            }
        }
        do {
            let (user, domain) = Self.splitUser(creds.user, domain: creds.domain)
            // The helper shuts itself in a sandbox before it connects: it may write only into the
            // clipboard folder and cannot read the connections and keys.
            let box = RdpClipboard.tempRoot
            try? FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
            try h.start(.init(executable: Self.helperURL, host: n.host, port: n.port, user: user, domain: domain,
                              password: creds.password, width: g.width, height: g.height, options: options,
                              writable: box.path, hidden: AppModel.shared.hiddenFolders))
        } catch {
            helper = nil
            throw ConnectError(message: L.t("main.helperStartFailed", error.localizedDescription))
        }
        Log.shared.info("rdp \(n.host):\(n.port) session \(tid.prefix(8)) starting \(g.width)x\(g.height) \(options)")
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in waiter = c }
        RdpClipboard.shared.sessionReady(self)
    }

    private func resolveWaiter(_ error: Error?) {
        guard let w = waiter else { return }
        waiter = nil
        if let error { w.resume(throwing: error) } else { w.resume() }
    }

    func send(_ data: Data) {
        guard ready else { return }
        helper?.send(data)
    }

    private func handle(_ e: RdpEvent, from h: RdpHelperProcess) {
        guard h === helper else { return }
        switch e {
        case .size(let w, let hgt):
            remoteSize = CGSize(width: w, height: hgt)
            canvas.resizeFramebuffer(width: w, height: hgt)
        case .tile(let x, let y, let w, let hgt, let rgba):
            canvas.drawTile(x: x, y: y, width: w, height: hgt, rgba: rgba)
        case .frameEnd:
            canvas.present()
            if !hasPicture {
                hasPicture = true
                // Connected while another tab was in front.
                checkVisibility()
            }
        case .info(let text):
            var d: [String: String] = [:]
            for line in text.split(separator: "\n") {
                if let i = line.firstIndex(of: "=") { d[String(line[..<i])] = String(line[line.index(after: i)...]) }
            }
            info = d
        case .log(let text):
            if text == "connected" {
                ready = true
                canvas.capsSent = nil
                resolveWaiter(nil)
                viewChanged()
                Log.shared.info("rdp session \(state.id.prefix(8)) connected")
            } else if text == "retrying" {
                state.retrying = true
                VpnController.shared.retrying(state.id)
            } else if text.hasPrefix("error:") {
                helperError = String(text.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                helperErrorRaw = true
            } else if text.hasPrefix("ended:") {
                serverEnded = String(text.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            } else if text.hasPrefix("copy:") {
                // Files copied from the server: how long it took, or why it stopped. No names.
                Log.shared.info("rdp session \(state.id.prefix(8)) \(text)")
            }
        case .cursorNew(let id, let w, let hgt, let hx, let hy, let rgba):
            canvas.addCursor(id: id, width: w, height: hgt, hotX: hx, hotY: hy, rgba: rgba)
        case .cursorSet(let id): canvas.setCursor(id)
        case .cursorGone(let id): canvas.removeCursor(id)
        case .cursorHide: canvas.hideCursor()
        case .cursorDefault: canvas.defaultCursor()
        case .clipboard(let text): RdpClipboard.shared.serverText(text, from: self)
        case .image(let dib, let data): RdpClipboard.shared.serverImage(data, dib: dib, from: self)
        case .imageRequest(let dib): RdpClipboard.shared.imageRequested(dib: dib, by: self)
        case .files(let list): RdpClipboard.shared.serverFiles(list, from: self)
        case .fileProgress(let up, let index, let count, let done, let total):
            RdpClipboard.shared.progress(self, upload: up, index: index, count: count, done: done, total: total)
        case .filesDone(let folder): RdpClipboard.shared.filesDownloaded(folder, by: self)
        case .filesError(let code): RdpClipboard.shared.filesFailed(code, in: self)
        case .certificate(let host, let port, let pem):
            checkCertificate(host: host, port: port, pem: pem, helper: h)
        case .unknown:
            break
        }
    }

    /// The server's certificate (check on): a trusted one for this address passes; otherwise ask.
    private func checkCertificate(host: String, port: Int, pem: String, helper h: RdpHelperProcess) {
        let chain = pem.components(separatedBy: "-----END CERTIFICATE-----").compactMap { part -> Data? in
            let body = part.components(separatedBy: "\n").filter { !$0.hasPrefix("-----") && !$0.isEmpty }.joined()
            return body.isEmpty ? nil : Data(base64Encoded: body)
        }
        let cert = TlsCertificate(chain: chain)
        let name = host.isEmpty ? node.host : host
        let p = port == 0 ? node.port : port
        let sid = state.id
        Task { @MainActor in
            var ok = false
            if !chain.isEmpty {
                if FilesSession.systemTrusts(cert, host: name) {
                    ok = true
                } else {
                    let entry = TrustEntry(kind: .tls, host: name, port: p, fingerprint: cert.fingerprint,
                                           subject: Self.subject(chain[0]), issuer: X509Info(der: chain[0])?.issuerName,
                                           validTo: FilesSession.validTo(cert),
                                           savedAt: ISO8601DateFormatter().string(from: Date()))
                    ok = await Sessions.shared.checkTrust(entry, enabled: true, session: sid,
                                                          why: TrustReason(der: chain[0], host: name, rdp: true))
                }
            }
            if !ok {
                helperError = L.t("trust.declined")
                helperErrorRaw = false
                declined = true
            }
            h.send(RdpProtocol.certAnswer(ok))
        }
    }

    /// The tab's size from the window when the view isn't laid out yet.
    static func estimatedTabSize() -> CGSize {
        let model = AppModel.shared
        guard let w = NSApp.keyWindow ?? NSApp.mainWindow else { return CGSize(width: 1280, height: 800) }
        let r = w.contentLayoutRect
        let side = model.sidebarVisible ? CGFloat(model.settings.int("sidebarWidth")) : 0
        return CGSize(width: max(640, r.width - side), height: max(480, w.frame.height - 39))
    }

    /// "DOMAIN\\user" (or "DOMAIN/user") in the username wins over the domain field, as in Orkestro.
    /// "user@domain" stays as it is (Windows takes it as it is).
    static func splitUser(_ user: String, domain: String) -> (String, String) {
        if let i = user.firstIndex(where: { $0 == "\\" || $0 == "/" }), i != user.startIndex {
            return (String(user[user.index(after: i)...]), String(user[..<i]))
        }
        return (user, domain)
    }

    static func subject(_ der: Data) -> String? {
        guard let c = SecCertificateCreateWithData(nil, der as CFData) else { return nil }
        return SecCertificateCopySubjectSummary(c) as String?
    }

    private func exited(_ status: Int32, log: [String], from h: RdpHelperProcess, tab: String) {
        guard h === helper else { return }
        helper = nil
        let wasReady = ready
        ready = false
        RdpClipboard.shared.sessionGone(self)
        canvas.releaseAll()
        if !wasReady {
            let head = helperError ?? L.t("main.helperExited", String(status))
            let text = helperError != nil ? head : ([head, ""] + log.suffix(12)).joined(separator: "\n")
            let noAnswer = Self.looksLikeNoAnswer(helperError ?? log.joined(separator: " "))
            // A known FreeRDP error in plain words ("Wrong username or password"), as in
            // Orkestro; FreeRDP's own text goes under it.
            if helperErrorRaw, let plain = ErrorExplain.text(helperError) {
                resolveWaiter(ConnectError(message: plain, noAnswer: noAnswer, details: text))
            } else {
                resolveWaiter(ConnectError(message: text, noAnswer: noAnswer, declined: declined))
            }
            return
        }
        // The server said why it closed the session: that is what the tab shows (a library's
        // error beside it says the same in other words).
        if let why = serverEnded {
            Log.shared.info("rdp session \(tab.prefix(8)) ended by the server: \(why)")
            Sessions.shared.endedByServer(tab, reason: RdpEndReason.text(why))
            return
        }
        Log.shared.info("rdp session \(tab.prefix(8)) ended (\(status))\(helperError.map { ": \($0)" } ?? "")")
        Sessions.shared.ended(tab, error: helperError, explain: helperErrorRaw)
    }

    /// The server gave no answer at all (worth one more try after a fresh VPN).
    static func looksLikeNoAnswer(_ s: String) -> Bool {
        let t = s.lowercased()
        return t.contains("timed out") || t.contains("timeout") || t.contains("no route") || t.contains("unreachable")
            || t.contains("does not respond")
    }

    func close() {
        resizeTimer?.invalidate()
        resizeTimer = nil
        pauseTimer?.invalidate()
        pauseTimer = nil
        canvas.paused = false
        if let h = helper {
            helper = nil
            h.stop()
            RdpClipboard.shared.sessionGone(self)
        }
        ready = false
        canvas.releaseAll()
        resolveWaiter(CancellationError())
    }

    // MARK: on screen or not

    /// How long a tab is still drawn after it has left the screen: nothing to catch up on when
    /// going to and fro.
    private static let pauseAfter: TimeInterval = 10

    /// The active tab changed, or the window was minimized, hidden (⌘H) or brought back.
    static func visibilityChanged() {
        for s in Sessions.shared.rdp.values { s.checkVisibility() }
    }

    private var onScreen: Bool {
        guard AppModel.shared.activeTabId == state.id, !NSApp.isHidden, let w = canvas.window else { return false }
        return !w.isMiniaturized
    }

    /// A tab nobody can see is not drawn (battery); its picture still comes and is kept, so that
    /// back on screen the present one is there at once. 1.2-beta5 – beta7 also asked the server not
    /// to send it: Windows then stops drawing the session, and on the way back it put its screen
    /// together anew before the user's eyes, for seconds (the owner: "everything flickers").
    func checkVisibility() {
        if onScreen {
            pauseTimer?.invalidate()
            pauseTimer = nil
            canvas.paused = false
        } else if hasPicture, !canvas.paused, pauseTimer == nil {
            pauseTimer = Timer.scheduledTimer(withTimeInterval: Self.pauseAfter, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.pauseTimer = nil
                    if !self.onScreen { self.canvas.paused = true }
                }
            }
        }
    }

    // MARK: size

    /// The view changed size (or density / settings): ask the server for a matching desktop, debounced.
    func viewChanged() {
        resizeTimer?.invalidate()
        resizeTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.requestSize() }
        }
    }

    func requestSize() {
        guard ready, canvas.bounds.width > 0 else { return }
        let scale = canvas.window?.backingScaleFactor ?? 2
        let g = RdpConfig.geometry(width: canvas.bounds.width, height: canvas.bounds.height, backingScale: scale, display: display)
        canvas.ratio = g.ratio
        canvas.fixed = g.fixed
        canvas.layoutPicture()
        guard !g.fixed, g != lastRequest else { return }
        lastRequest = g
        helper?.send(RdpProtocol.resize(width: g.width, height: g.height, desktopScale: g.desktopScale, deviceScale: g.deviceScale))
    }

    func sendCtrlAltDel() {
        for m in RdpInput.ctrlAltDel() { send(m) }
    }
}

/// Holds the RDP canvas without passing its size on: no intrinsic size, no constraints, and it
/// gives way to any size it is offered.
final class RdpContainer: NSView {
    let canvas: RdpCanvasView

    init(canvas: RdpCanvasView) {
        self.canvas = canvas
        super.init(frame: .zero)
        clipsToBounds = true
        canvas.removeFromSuperview()
        canvas.translatesAutoresizingMaskIntoConstraints = true
        canvas.autoresizingMask = []
        addSubview(canvas)
        for o: NSLayoutConstraint.Orientation in [.horizontal, .vertical] {
            setContentCompressionResistancePriority(.init(1), for: o)
            setContentHuggingPriority(.init(1), for: o)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }
    override var fittingSize: NSSize { .zero }

    override func layout() {
        super.layout()
        if canvas.frame != bounds { canvas.frame = bounds }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if canvas.frame != bounds { canvas.frame = bounds }
    }
}

/// The RDP tab: the remote desktop, or the connecting / ended screen over it.
struct RdpTab: View {
    @Environment(AppModel.self) private var model
    let tabId: String

    var body: some View {
        let st = Sessions.shared.state(tabId)
        let s = Sessions.shared.rdp[tabId]
        ZStack(alignment: .top) {
            if let s {
                // Black behind the remote picture: RdpCanvasView's own background.
                RdpHost(session: s, focusRequest: model.activeTabId == tabId ? model.focusRequest : -1)
            }
            if let st {
                // Until the picture is there, as for a first connection.
                if st.status == .returning || (st.status == .ready && st.coming != nil && s?.hasPicture == false) {
                    ReturningCenter(state: st)
                } else if st.status == .connecting || (st.status == .ready && s?.hasPicture == false)
                    || (st.status == .error && s?.remoteSize == .zero) {
                    ConnectingOverlay(state: st)
                } else if st.status == .closed || st.status == .error {
                    EndedCenter(state: st)
                }
            }
        }
        .sheet(isPresented: Binding(get: { s?.showInfo ?? false }, set: { s?.showInfo = $0 })) {
            if let s { RdpInfoSheet(session: s) }
        }
        .onChange(of: model.settings) { s?.viewChanged() }
        .onChange(of: model.nodes) { s?.viewChanged() }
    }
}

struct RdpHost: NSViewRepresentable {
    let session: RdpSession
    let focusRequest: Int

    /// The canvas sits in a plain container that accepts any size and fits the canvas to itself:
    /// while the window shrank, the remote picture kept its old size for a moment and the split
    /// view collapsed the sidebar for lack of room.
    func makeNSView(context: Context) -> RdpContainer { RdpContainer(canvas: session.canvas) }

    /// Exactly the room it gets (see TerminalHost).
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: RdpContainer, context: Context) -> CGSize? {
        guard let w = proposal.width, let h = proposal.height else { return nil }
        return CGSize(width: w, height: h)
    }

    func updateNSView(_ c: RdpContainer, context: Context) {
        let v = c.canvas
        guard focusRequest >= 0 else { return }
        DispatchQueue.main.async {
            if v.window?.attachedSheet == nil { v.window?.makeFirstResponder(v) }
        }
    }
}

/// What was actually negotiated, with Copy (for diagnosing).
struct RdpInfoSheet: View {
    @Environment(AppModel.self) private var model
    let session: RdpSession

    private func onOff(_ v: String?) -> String { v == "1" ? L.t("info.yes") : v == "0" ? L.t("info.no") : "—" }

    private var rows: [(String, String)] {
        let i = session.info
        let n = session.node
        let c = session.canvas
        let gfx = Tree.inherited(model.nodes, id: n.id, global: model.settings.string("rdpGfx")) { $0.option("gfx") }
        let from = gfx.source == .global ? L.t("info.fromDefault") : gfx.source == .folder ? L.t("info.fromFolder") : ""
        let conn = i["connectionType"] == "6" ? "LAN" : i["connectionType"] == "7" ? "Auto-detect" : (i["connectionType"] ?? "—")
        let scalePct = session.remoteSize.width > 0 ? Int(c.pictureRect.width / session.remoteSize.width * 100 * (c.window?.backingScaleFactor ?? 1)) : 0
        let backing = c.window?.backingScaleFactor ?? 1
        return [
            (L.t("info.server"), "\(n.host):\(n.port)"),
            (L.t("info.serverScreen"), i["desktop"] ?? "\(Int(session.remoteSize.width))×\(Int(session.remoteSize.height))"),
            (L.t("info.window"), "\(Int(c.bounds.width))×\(Int(c.bounds.height))"),
            (L.t("info.scale"), c.pixelExact ? L.t("info.pixelExact") : L.t("info.fitted", scalePct)),
            ("DPI", "\(Int(backing * 72)) (Retina ×\(backing.formatted()))"),
            ("High DPI", session.display.hidpi ? L.t("info.yes") : L.t("info.no")),
            (L.t("info.sentScale"), i["desktopScale"].map { "\($0)% / device \(i["deviceScale"] ?? "100")%" } ?? "—"),
            (L.t("settings.clipboard"), onOff(i["clipboard"])),
            (L.t("settings.sound"), i["audio"].map { L.t("settings.sounds.\($0)") } ?? "—"),
            ("NLA", onOff(i["nla"])),
            (L.t("settings.certCheck"), onOff(i["certificateCheck"])),
            (L.t("info.graphicsMode"), L.t("settings.gfx.\(gfx.value)") + from),
            (L.t("info.pipeline"), i["graphicsPipeline"] ?? "—"),
            (L.t("info.h264"), onOff(i["h264Offered"])),
            ("RemoteFX", onOff(i["remoteFx"])),
            (L.t("info.connType"), conn + (i["retriedWithAutodetect"] == "1" ? L.t("info.retried") : "")),
            ("Bandwidth auto-detect", onOff(i["networkAutoDetect"])),
            (L.t("info.perfFlags"), i["performanceFlags"] ?? "—"),
            ("  " + L.t("settings.perf.font"), onOff(i["fontSmoothing"])),
            ("  " + L.t("info.composition"), onOff(i["desktopComposition"])),
            ("  " + L.t("settings.perf.themes"), onOff(i["visualStyles"])),
            ("  " + L.t("settings.perf.wallpaper"), onOff(i["wallpaper"])),
            ("  " + L.t("settings.perf.menuanim"), onOff(i["menuAnimations"])),
            ("  " + L.t("info.dragContents"), onOff(i["fullWindowDrag"])),
            (L.t("info.colorDepth"), i["colorDepth"].map { L.t("info.bits", $0) } ?? "—")
        ]
    }

    var body: some View {
        let r = rows
        VStack(alignment: .leading, spacing: 12) {
            Text(L.t("info.title", session.node.name)).font(.headline)
            ScrollView {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 3) {
                    ForEach(Array(r.enumerated()), id: \.offset) { _, row in
                        GridRow {
                            Text(row.0).foregroundStyle(.secondary)
                            Text(row.1).gridColumnAlignment(.trailing).textSelection(.enabled)
                        }
                    }
                }
                .font(.system(size: 12))
                .padding(10)
            }
            .frame(maxHeight: 420)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Spacer()
                Button(L.t("common.copy")) {
                    let text = r.map { "\($0.0.trimmingCharacters(in: .whitespaces)): \($0.1)" }.joined(separator: "\n")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    model.toast(L.t("common.copied"))
                }
                Button(L.t("common.close")) { session.showInfo = false }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}
#endif
