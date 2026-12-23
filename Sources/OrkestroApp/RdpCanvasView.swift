#if os(macOS)
import AppKit
import Carbon
import OrkestroCore
import QuartzCore

/// The remote desktop: the picture (drawn with Metal from the helper's tiles; a plain image layer
/// if Metal can't be set up) and all input.
/// Everything about keys, focus and cursors here is not checked on a Mac yet.
final class RdpCanvasView: NSView {
    weak var session: RdpSession?

    // MARK: picture

    private var framebuffer: CGContext?
    private let picture = CALayer()
    /// Metal drawing; nil = the image layer (Settings → RDP → Rendering, or
    /// `defaults write … rdpRenderer cg`, or Metal could not be set up).
    private var metal: RdpMetalRenderer?
    private var metalFailed = false
    /// At most one Metal draw per display refresh, and only when something changed.
    private var link: CADisplayLink?
    private var needsFrame = false
    /// The tab can't be seen: frames are kept, not drawn; the last one is drawn when it can.
    var paused = false {
        didSet {
            guard oldValue && !paused else { return }
            present()
            // Now, not with the display's next refresh: the old picture is not to be seen.
            if metal != nil { tick() }
        }
    }
    /// Remote pixels per point (from the geometry), and whether the resolution is fixed.
    var ratio: Double = 1
    var fixed = false
    private(set) var pixelExact = false
    /// Where the picture is, in view coordinates.
    private(set) var pictureRect = CGRect.zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // Black behind the picture (the owner's choice, 0.76): the window's colour flashed white
        // while the picture was being made anew, and showed around a picture of another size.
        // The only black background of the RDP tab (0.78 removed the doubled ones).
        layer?.backgroundColor = NSColor.black.cgColor
        picture.contentsGravity = .resize
        picture.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
        layer?.addSublayer(picture)
        applyRenderer()
        updateTracking()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Follow the Rendering setting: swap the Metal layer and the image layer, also while a
    /// session is open.
    private func applyRenderer() {
        let want = !metalFailed && AppModel.shared.settings.string("rdpRenderer") != "cg"
            && UserDefaults.standard.string(forKey: "rdpRenderer") != "cg"
        if want, metal == nil {
            guard let m = RdpMetalRenderer() else { metalFailed = true; return }
            metal = m
            if let fb = framebuffer { m.resize(width: fb.width, height: fb.height) }
            picture.removeFromSuperlayer()
            picture.contents = nil
            layer?.addSublayer(m.layer)
            startLink()
        } else if !want, let m = metal {
            m.layer.removeFromSuperlayer()
            metal = nil
            link?.invalidate()
            link = nil
            layer?.addSublayer(picture)
            present()
        }
    }

    private func startLink() {
        link?.invalidate()
        link = nil
        guard metal != nil, window != nil else { return }
        link = displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
        requestFrame()
    }

    func resizeFramebuffer(width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        framebuffer = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        framebuffer?.setFillColor(NSColor.black.cgColor)
        framebuffer?.fill(CGRect(x: 0, y: 0, width: width, height: height))
        metal?.resize(width: width, height: height)
        layoutPicture()
    }

    /// Copy a tile (RGBA rows, top row first) into the frame; shown at the next present().
    func drawTile(x: Int, y: Int, width: Int, height: Int, rgba: Data) {
        guard let fb = framebuffer, let base = fb.data, rgba.count >= width * height * 4 else { return }
        let fw = fb.width, fh = fb.height, bpr = fb.bytesPerRow
        let w = min(width, fw - x), h = min(height, fh - y)
        guard x >= 0, y >= 0, w > 0, h > 0 else { return }
        rgba.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            guard let s = src.baseAddress else { return }
            for row in 0..<h {
                memcpy(base + (y + row) * bpr + x * 4, s + row * width * 4, w * 4)
            }
        }
        metal?.markDirty(x: x, y: y, width: w, height: h)
    }

    /// A whole frame has arrived: show it at once (never half-updated).
    func present() {
        if paused { return }
        if metal != nil {
            requestFrame()
            return
        }
        guard let img = framebuffer?.makeImage() else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.contents = img
        CATransaction.commit()
    }

    /// 1:1 when the remote size matches the view (±2 points), from the top-left corner;
    /// otherwise fitted and centered.
    func layoutPicture() {
        applyRenderer()
        guard let fb = framebuffer, bounds.width > 0 else { return }
        let w = Double(fb.width), h = Double(fb.height)
        let cssW = w / ratio, cssH = h / ratio
        pixelExact = !fixed && abs(cssW - bounds.width) <= 2 && abs(cssH - bounds.height) <= 2
        if pixelExact {
            pictureRect = CGRect(x: 0, y: bounds.height - cssH, width: cssW, height: cssH)
        } else {
            let s = min(bounds.width / w, bounds.height / h)
            let pw = w * s, ph = h * s
            pictureRect = CGRect(x: (bounds.width - pw) / 2, y: (bounds.height - ph) / 2, width: pw, height: ph)
        }
        let scale = window?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let metal {
            // On the screen's pixel grid: a picture off it by a fraction of a point is blurred.
            let px = { (v: CGFloat) in (v * scale).rounded() / scale }
            let r = CGRect(x: px(pictureRect.minX), y: px(pictureRect.minY), width: px(pictureRect.width), height: px(pictureRect.height))
            metal.layer.frame = r
            metal.layer.contentsScale = scale
            // Always drawn in the screen's own pixels, so nothing is left for the system to
            // scale (it smooths, and server text without font smoothing went soft). In the exact
            // mode each remote pixel becomes a clean block, as the image layer did it.
            metal.layer.drawableSize = CGSize(width: max(1, (r.width * scale).rounded()), height: max(1, (r.height * scale).rounded()))
            metal.layer.magnificationFilter = pixelExact ? .nearest : .linear
            metal.layer.minificationFilter = pixelExact ? .nearest : .linear
        } else {
            picture.frame = pictureRect
            picture.magnificationFilter = pixelExact ? .nearest : .linear
            picture.minificationFilter = pixelExact ? .nearest : .trilinear
            picture.contentsScale = scale
        }
        CATransaction.commit()
        if metal != nil { requestFrame() }
    }

    private func requestFrame() {
        needsFrame = true
        if !paused { link?.isPaused = false }
    }

    /// The display's refresh: draw the frame if it changed, then rest until the next change.
    @objc private func tick() {
        guard needsFrame, !paused, let metal, let fb = framebuffer, let base = fb.data else {
            link?.isPaused = true
            return
        }
        let filter: RdpMetalRenderer.Filter = pixelExact ? .nearest
            : metal.layer.drawableSize.width < Double(fb.width) * 0.75 ? .mipmapped : .linear
        if metal.draw(frame: UnsafeRawPointer(base), bytesPerRow: fb.bytesPerRow, filter: filter) {
            needsFrame = false
            link?.isPaused = true
        }
    }

    override func layout() {
        super.layout()
        layoutPicture()
        sizeMayBeReal()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutPicture()
        session?.viewChanged()
        sizeMayBeReal()
    }

    // MARK: the first real size

    private var sizeWaiters: [CheckedContinuation<Void, Never>] = []

    /// In a window and laid out to a size a desktop can have.
    private var hasRealSize: Bool { window != nil && bounds.width >= 100 }

    /// Returns once the view is in its window with its real size: at once if it already is,
    /// otherwise when the layout says so, and after `timeout` at the latest (a tab that is
    /// never shown).
    func waitForRealSize(timeout: TimeInterval) async {
        if hasRealSize { return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            sizeWaiters.append(c)
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                MainActor.assumeIsolated { self.releaseSizeWaiters() }
            }
        }
    }

    private func sizeMayBeReal() {
        if !sizeWaiters.isEmpty && hasRealSize { releaseSizeWaiters() }
    }

    private func releaseSizeWaiters() {
        let waiting = sizeWaiters
        sizeWaiters = []
        for c in waiting { c.resume() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        session?.viewChanged()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        link?.invalidate()
        link = nil
        if let w = window {
            NotificationCenter.default.addObserver(self, selector: #selector(windowResigned), name: NSWindow.didResignKeyNotification, object: w)
            startLink()
        }
        session?.viewChanged()
        session?.checkVisibility()
        sizeMayBeReal()
    }

    @objc private func windowResigned() { releaseAll() }

    // MARK: cursor

    private var cursors: [UInt32: NSCursor] = [:]
    private var current: NSCursor = .arrow

    private static let invisible: NSCursor = {
        let img = NSImage(size: NSSize(width: 1, height: 1))
        return NSCursor(image: img, hotSpot: .zero)
    }()

    func addCursor(id: UInt32, width: Int, height: Int, hotX: Int, hotY: Int, rgba: Data) {
        guard width > 0, height > 0, rgba.count >= width * height * 4,
              let provider = CGDataProvider(data: rgba as CFData),
              let cg = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return }
        // In High DPI the server draws the cursor in screen pixels: shown at its normal size, sharp.
        let scale = max(1, ratio)
        let img = NSImage(cgImage: cg, size: NSSize(width: Double(width) / scale, height: Double(height) / scale))
        cursors[id] = NSCursor(image: img, hotSpot: NSPoint(x: Double(hotX) / scale, y: Double(hotY) / scale))
    }

    func setCursor(_ id: UInt32) { use(cursors[id] ?? .arrow) }
    /// The server won't name it again (another one has its place). If it is the one shown now, it
    /// stays shown until the next.
    func removeCursor(_ id: UInt32) { cursors[id] = nil }
    func dropCursors() { cursors = [:] }
    func hideCursor() { use(Self.invisible) }
    func defaultCursor() { use(.arrow) }

    private func use(_ c: NSCursor) {
        current = c
        window?.invalidateCursorRects(for: self)
        if let w = window, w.isKeyWindow, bounds.contains(convert(w.mouseLocationOutsideOfEventStream, from: nil)) { c.set() }
    }

    override func resetCursorRects() {
        addCursorRect(pictureRect, cursor: current)
    }

    // MARK: mouse

    private var tracking: NSTrackingArea?
    private var buttonsDown = Set<Int>()
    private var lastPos = (x: 0, y: 0)

    private func updateTracking() {
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    override func cursorUpdate(with event: NSEvent) { current.set() }

    private func remote(_ e: NSEvent) -> (x: Int, y: Int) {
        guard let fb = framebuffer, pictureRect.width > 0 else { return (0, 0) }
        let p = convert(e.locationInWindow, from: nil)
        let x = Int(((p.x - pictureRect.minX) / pictureRect.width * Double(fb.width)).rounded())
        let y = Int(((pictureRect.maxY - p.y) / pictureRect.height * Double(fb.height)).rounded())
        return (max(0, min(fb.width - 1, x)), max(0, min(fb.height - 1, y)))
    }

    private func move(_ e: NSEvent) {
        let p = remote(e)
        lastPos = p
        session?.send(RdpProtocol.mouse(flags: RdpInput.ptrMove, x: p.x, y: p.y))
    }

    override func mouseMoved(with e: NSEvent) { move(e) }
    override func mouseDragged(with e: NSEvent) { move(e) }
    override func rightMouseDragged(with e: NSEvent) { move(e) }
    override func otherMouseDragged(with e: NSEvent) { move(e) }

    /// Mac buttons: 0 left, 1 right, 2 middle, 3 back, 4 forward.
    private func button(_ n: Int, down: Bool, _ e: NSEvent) {
        if down {
            window?.makeFirstResponder(self)
            syncCaps(e.modifierFlags)
        }
        let p = remote(e)
        lastPos = p
        switch n {
        case 3, 4:
            let b = n == 3 ? RdpInput.xBack : RdpInput.xForward
            session?.send(RdpProtocol.xmouse(flags: (down ? RdpInput.xDown : 0) | b, x: p.x, y: p.y))
        default:
            let b = n == 1 ? RdpInput.ptrRight : n == 2 ? RdpInput.ptrMiddle : RdpInput.ptrLeft
            session?.send(RdpProtocol.mouse(flags: (down ? RdpInput.ptrDown : 0) | b, x: p.x, y: p.y))
        }
        if down { buttonsDown.insert(n) } else { buttonsDown.remove(n) }
    }

    override func mouseDown(with e: NSEvent) {
        // Control-click is a right click on a Mac; on the server it stays Ctrl + click.
        button(0, down: true, e)
    }

    override func mouseUp(with e: NSEvent) { button(0, down: false, e) }
    override func rightMouseDown(with e: NSEvent) { button(1, down: true, e) }
    override func rightMouseUp(with e: NSEvent) { button(1, down: false, e) }
    override func otherMouseDown(with e: NSEvent) { button(e.buttonNumber, down: true, e) }
    override func otherMouseUp(with e: NSEvent) { button(e.buttonNumber, down: false, e) }

    /// No context menu of our own over the desktop.
    override func menu(for event: NSEvent) -> NSMenu? { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var wheelV = WheelAccumulator(pointsPerNotch: 30)
    private var wheelH = WheelAccumulator(pointsPerNotch: 30)

    override func scrollWheel(with e: NSEvent) {
        let speed = WheelAccumulator.points(AppModel.shared.settings.string("scrollSpeed"))
        wheelV.pointsPerNotch = speed
        wheelH.pointsPerNotch = speed
        let discrete = !e.hasPreciseScrollingDeltas
        // AppKit: positive = content moves down (scrolling up) — RDP: positive = up.
        if e.scrollingDeltaY != 0 {
            let n = wheelV.feed(e.scrollingDeltaY, discrete: discrete)
            if n != 0 { session?.send(RdpProtocol.wheel(delta: n * RdpInput.notch, horizontal: false)) }
        }
        // AppKit: positive = content moves right (scrolling left) — RDP: positive = right.
        if e.scrollingDeltaX != 0 {
            let n = wheelH.feed(e.scrollingDeltaX, discrete: discrete)
            if n != 0 { session?.send(RdpProtocol.wheel(delta: -n * RdpInput.notch, horizontal: true)) }
        }
    }

    // MARK: keyboard

    override var acceptsFirstResponder: Bool { true }

    /// Caps Lock state last told to the server (nil = unknown).
    var capsSent: Bool?
    private var pressed: [UInt16: (code: Int, flags: Int)] = [:]
    /// Keys pressed while ⌘ is held: macOS sends no key-up for them, so they are released with ⌘.
    private var heldWithCmd = Set<UInt16>()
    /// Keys sent as characters (typing by characters): their key-up is not sent.
    private var typedAsChar = Set<UInt16>()

    private var isISO: Bool { Int(KBGetLayoutType(Int16(LMGetKbdType()))) == Int(kKeyboardISO) }

    private func syncCaps(_ flags: NSEvent.ModifierFlags) {
        let on = flags.contains(.capsLock)
        guard capsSent != on else { return }
        capsSent = on
        session?.send(RdpProtocol.syncLocks(capsLock: on))
    }

    private func sendScan(_ key: UInt16, _ s: RdpKeys.Scan, release: Bool) {
        var flags = s.extended ? RdpInput.keyExtended : 0
        if release {
            flags |= RdpInput.keyRelease
            pressed[key] = nil
        } else {
            pressed[key] = (s.code, flags)
        }
        session?.send(RdpProtocol.key(flags: flags, scancode: s.code))
    }

    private func sendChars(_ text: String) {
        for unit in text.utf16 {
            session?.send(RdpProtocol.unicode(flags: 0, code: unit))
            session?.send(RdpProtocol.unicode(flags: RdpInput.keyRelease, code: unit))
        }
    }

    /// A printable character from a key press without ⌘ / ⌃ / ⌥, or nil.
    private func typed(_ e: NSEvent) -> String? {
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        guard mods.isEmpty, let c = e.characters, c.count == 1, let u = c.unicodeScalars.first,
              u.value >= 0x20, !(0xF700...0xF8FF).contains(u.value), u.value != 0x7F
        else { return nil }
        return c
    }

    private func key(_ e: NSEvent, release: Bool) {
        guard let session, session.ready else { return }
        syncCaps(e.modifierFlags)
        let code = e.keyCode
        if release && typedAsChar.remove(code) != nil { return }
        if !release && RdpConfig.input(session.node, settings: AppModel.shared.settings) == .chars, let ch = typed(e) {
            typedAsChar.insert(code)
            sendChars(ch)
            return
        }
        if let s = RdpKeys.scan(code, iso: isISO) {
            if !release && e.modifierFlags.contains(.command) { heldWithCmd.insert(code) }
            if release { heldWithCmd.remove(code) }
            if !release && e.isARepeat, pressed[code] == nil { pressed[code] = (s.code, s.extended ? RdpInput.keyExtended : 0) }
            sendScan(code, s, release: release)
        } else if !release, let ch = typed(e) ?? e.characters, !ch.isEmpty {
            // A key without a scancode: its character as Unicode.
            sendChars(ch)
        }
    }

    override func keyDown(with e: NSEvent) { key(e, release: false) }
    override func keyUp(with e: NSEvent) { key(e, release: true) }

    /// While a connected desktop has the keyboard, ⌘ combinations go to the server, not the menu.
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard window?.firstResponder === self, session?.ready == true, e.type == .keyDown else {
            return super.performKeyEquivalent(with: e)
        }
        key(e, release: false)
        return true
    }

    /// Modifiers: each Mac modifier sends what the settings say (⌘ → Ctrl by default).
    override func flagsChanged(with e: NSEvent) {
        guard let session, session.ready else { return }
        let code = e.keyCode
        if code == RdpKeys.capsLock {
            // macOS reports Caps Lock as a state, not as presses: the server gets the state.
            syncCaps(e.modifierFlags)
            return
        }
        // Before the modifier itself, as Orkestro does on every key: the server lets go of all keys
        // when it gets the lock state, so sent later (with the next key) it released this
        // modifier, and the first ⌘V after coming back to the window typed a plain "v".
        syncCaps(e.modifierFlags)
        guard let m = RdpKeys.modifier(code) else { return }
        let flag: NSEvent.ModifierFlags = m.key == .shift ? .shift : m.key == .ctrl ? .control : m.key == .alt ? .option : .command
        // Down when its flag is set and this side wasn't already down.
        let down = e.modifierFlags.contains(flag) && pressed[code] == nil
        let mods = RdpConfig.mods(session.node, settings: AppModel.shared.settings)
        if let s = RdpKeys.modifierScan(mods[m.key] ?? .none, right: m.right) {
            if down || pressed[code] != nil { sendScan(code, s, release: !down) }
        } else {
            pressed[code] = nil
        }
        if m.key == .cmd && !down {
            for k in heldWithCmd {
                if let p = pressed[k] { sendScan(k, RdpKeys.Scan(p.code, ext: p.flags & RdpInput.keyExtended != 0), release: true) }
            }
            heldWithCmd.removeAll()
        }
    }

    override func resignFirstResponder() -> Bool {
        releaseAll()
        return super.resignFirstResponder()
    }

    /// Losing the keyboard: release everything so nothing stays stuck on the server.
    func releaseAll() {
        if let session, session.ready {
            for (_, k) in pressed { session.send(RdpProtocol.key(flags: k.flags | RdpInput.keyRelease, scancode: k.code)) }
            for b in buttonsDown {
                switch b {
                case 3, 4:
                    session.send(RdpProtocol.xmouse(flags: b == 3 ? RdpInput.xBack : RdpInput.xForward, x: lastPos.x, y: lastPos.y))
                default:
                    let f = b == 1 ? RdpInput.ptrRight : b == 2 ? RdpInput.ptrMiddle : RdpInput.ptrLeft
                    session.send(RdpProtocol.mouse(flags: f, x: lastPos.x, y: lastPos.y))
                }
            }
        }
        pressed.removeAll()
        heldWithCmd.removeAll()
        typedAsChar.removeAll()
        buttonsDown.removeAll()
        capsSent = nil
    }
}
#endif
