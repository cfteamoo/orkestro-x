#if os(macOS)
import AppKit
import OrkestroCore
import SwiftUI

/// Palette of icon colors (same as Orkestro); index −1 = macOS accent, −2 = your own color.
enum Palette {
    static let colors: [String] = ["#007aff", "#a550a7", "#f74f9e", "#ff5257", "#f7821b", "#ffc600", "#62ba46", "#8c8c8c"]
    static let names = ["blue", "purple", "pink", "red", "orange", "yellow", "green", "graphite"]

    static func color(_ index: Int, custom: String) -> Color {
        if index == -2, let c = Color(hex: custom) { return c }
        if index >= 0, index < colors.count, let c = Color(hex: colors[index]) { return c }
        return .accentColor
    }
}

extension Color {
    init?(hex: String) {
        let s = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(
            .sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255,
            blue: Double(v & 0xFF) / 255)
    }

    var hexString: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .systemBlue
        return String(format: "#%02x%02x%02x", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }
}

/// SF Symbol for each kind.
func symbol(for kind: NodeKind, open: Bool = false) -> String {
    switch kind {
    case .folder: return open ? "folder" : "folder"
    case .rdp: return "display"
    case .ssh: return "apple.terminal"
    case .ftp: return "externaldrive.connected.to.line.below"
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // The system sidebar (MainView) with the toolbar buttons in the window's own toolbar, above
        // the sidebar (as in Royal TSX): drawn by macOS, the window buttons centred beside them.
        TreeView()
            .toolbar { SidebarToolbar(model: model) }
            .background(ToolbarDisplayMode(labels: false, compact: model.compactToolbar))
    }
}

/// Toolbar buttons chosen in Settings, in their order. The ones that don't fit in the sidebar's
/// width go into our own » at the end of the row (a menu with their names); macOS's own », in
/// the window's far corner, is then not needed.
/// Without labels they are our own views, so the icon size is ours (17 pt compact, 20 regular —
/// macOS shrinks its own toolbar images in the compact toolbar); with labels, the system's items
/// (icon over label). Not checked on a Mac.
struct SidebarToolbar: ToolbarContent {
    let model: AppModel

    var body: some ToolbarContent {
        let buttons = model.settings.toolbar.filter { OrkestroCore.Settings.allToolbarButtons.contains($0) }
        // Always without labels (the owner removed the switch); a stored "on" is ignored.
        let labels = false
        let size: CGFloat = model.compactToolbar ? 17 : 20
        // How many icons the sidebar has room for after the window buttons (measured on the
        // owner's screenshots: the first icon starts at 76 pt, one icon takes its size + 16).
        let fit = model.sidebarVisible ? max(1, Int((model.sidebarWidthNow - 77) / (size + 16))) : buttons.count
        let shown = buttons.count <= fit ? buttons : Array(buttons.prefix(fit - 1))
        let rest = Array(buttons.dropFirst(shown.count))
        ToolbarItemGroup(placement: .automatic) {
            ForEach(shown, id: \.self) { b in
                if labels {
                    Button { run(b) } label: {
                        Label { Text(L.t("toolbarShort.\(b)")) } icon: { Self.image(b) }
                    }
                    .help(L.t("toolbar.\(b)"))
                    .disabled(!enabled(b))
                } else {
                    Button { run(b) } label: {
                        // The title is for macOS's own » menu, should it ever show the button there.
                        Label {
                            Text(L.t("toolbar.\(b)"))
                        } icon: {
                            Self.image(b, size: size)
                                // The sort button is lit while the manual order is on.
                                .foregroundStyle(b == "sort" && model.settings.sortManual ? Color.accentColor : Color.primary)
                        }
                        .labelStyle(.iconOnly)
                    }
                    .buttonStyle(ToolbarIconStyle(size: size))
                    .help(L.t("toolbar.\(b)"))
                    .disabled(!enabled(b))
                }
            }
            if !rest.isEmpty {
                ToolbarOverflowButton(size: size) { view in showOverflow(rest, under: view) }
            }
        }
        // No glass capsule under the icons (the system drew it off the window buttons' line).
        .sharedBackgroundVisibility(.hidden)
    }

    /// Filled Apple symbols (the owner's choice, like Royal TSX); the pencil, which Apple has
    /// only as an outline, is drawn filled in the same manner. Template images: the toolbar
    /// colours them.
    @ViewBuilder
    static func image(_ b: String, size: CGFloat? = nil) -> some View {
        if b == "properties" {
            if let size {
                Image(nsImage: filledPencil).renderingMode(.template).resizable().frame(width: size + 1, height: size + 1)
            } else {
                Image(nsImage: filledPencil)
            }
        } else if let size {
            Image(systemName: icon(b)).symbolVariant(.fill).font(.system(size: size, weight: .medium))
        } else {
            Image(systemName: icon(b)).symbolVariant(.fill)
        }
    }

    /// A filled pencil on a 20 pt canvas: body, ferrule and tip, as one template image.
    static let filledPencil: NSImage = {
        let img = NSImage(size: NSSize(width: 20, height: 20), flipped: true) { _ in
            let t = NSAffineTransform()
            t.translateX(by: 10, yBy: 10)
            t.rotate(byDegrees: 45)
            NSColor.black.setFill()
            // Body with a rounded top, split from the tip by a thin gap.
            let body = NSBezierPath(roundedRect: NSRect(x: -2.6, y: -9.5, width: 5.2, height: 13.5), xRadius: 1.4, yRadius: 1.4)
            body.transform(using: t as AffineTransform)
            body.fill()
            let tip = NSBezierPath()
            tip.move(to: NSPoint(x: -2.6, y: 5.2))
            tip.line(to: NSPoint(x: 2.6, y: 5.2))
            tip.line(to: NSPoint(x: 0, y: 9.6))
            tip.close()
            tip.transform(using: t as AffineTransform)
            tip.fill()
            return true
        }
        img.isTemplate = true
        return img
    }()

    static func icon(_ b: String) -> String {
        switch b {
        case "new-rdp": return "display"
        case "new-ssh": return "apple.terminal"
        case "new-ftp": return "externaldrive.connected.to.line.below"
        case "new-folder": return "folder.badge.plus"
        case "properties": return "pencil"
        case "copy-user": return "person"
        case "copy-pass": return "key"
        case "delete": return "trash"
        case "sort": return "arrow.up.arrow.down"
        case "settings": return "gearshape"
        case "collapse": return "folder.badge.minus"
        default: return "questionmark"
        }
    }

    /// Our » menu: the buttons that did not fit, with icons and names.
    private func showOverflow(_ rest: [String], under view: NSView?) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for b in rest {
            let action = VpnMenu.Action { run(b) }
            let item = NSMenuItem(title: L.t("toolbar.\(b)"), action: #selector(VpnMenu.Action.fire), keyEquivalent: "")
            item.target = action
            item.representedObject = action
            item.isEnabled = enabled(b)
            item.image = b == "properties" ? Self.filledPencil
                : NSImage(systemSymbolName: Self.icon(b) + ".fill", accessibilityDescription: nil)
                    ?? NSImage(systemSymbolName: Self.icon(b), accessibilityDescription: nil)
            menu.addItem(item)
        }
        guard let v = view, v.window != nil else {
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            return
        }
        menu.popUp(positioning: nil, at: NSPoint(x: v.bounds.minX, y: v.isFlipped ? v.bounds.maxY + 4 : v.bounds.minY - 4), in: v)
    }

    private func enabled(_ b: String) -> Bool {
        let sel = model.selected
        switch b {
        case "properties", "delete": return sel != nil
        case "copy-user", "copy-pass": return sel.map { !$0.isFolder } ?? false
        default: return true
        }
    }

    private func run(_ b: String) {
        switch b {
        case "new-rdp": model.newItem(.rdp)
        case "new-ssh": model.newItem(.ssh)
        case "new-ftp": model.newItem(.ftp)
        case "new-folder": model.newItem(.folder)
        case "properties": if let id = model.selectedId { model.edit(id) }
        case "copy-user": if let id = model.selectedId { model.copyUser(id) }
        case "copy-pass": if let id = model.selectedId { model.copyPassword(id) }
        case "delete": if let id = model.selectedId { model.delete(id) }
        case "sort": model.updateSettings { $0.set("sort", $0.sortManual ? "az" : "manual") }
        case "settings": openSettings()
        case "collapse": model.collapseAll()
        default: break
        }
    }
}

/// Our own » at the end of the sidebar's icons.
struct ToolbarOverflowButton: View {
    let size: CGFloat
    let show: (NSView?) -> Void
    @State private var anchor = MenuAnchor.Box()

    var body: some View {
        Button { show(anchor.view) } label: {
            Label {
                Text(L.t("toolbar.more"))
            } icon: {
                Image(systemName: "chevron.right.2").font(.system(size: size - 4, weight: .semibold))
            }
            .labelStyle(.iconOnly)
        }
        .buttonStyle(ToolbarIconStyle(size: size))
        .background(MenuAnchor(box: anchor))
        .help(L.t("toolbar.more"))
    }
}

/// A toolbar icon button of our own size: a light highlight while pressed, dimmed when disabled.
struct ToolbarIconStyle: ButtonStyle {
    let size: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        IconBody(configuration: configuration, size: size)
    }

    private struct IconBody: View {
        let configuration: Configuration
        let size: CGFloat
        @Environment(\.isEnabled) private var enabled
        @State private var hover = false

        var body: some View {
            configuration.label
                // As wide as the icon plus the same margin on each side: even gaps between icons
                // and at both ends of the capsule (equal cells left wide icons crowded).
                .padding(.horizontal, 7)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(configuration.isPressed ? 0.14 : hover ? 0.06 : 0)))
                .contentShape(Rectangle())
                .opacity(enabled ? 1 : 0.3)
                .onHover { hover = $0 }
        }
    }
}

/// Icons only, or icons with labels under them (the toolbar's display mode), and the compact or
/// regular window toolbar (Settings → Toolbar). Not checked on a Mac.
struct ToolbarDisplayMode: NSViewRepresentable {
    let labels: Bool
    let compact: Bool

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ v: NSView, context: Context) {
        let mode: NSToolbar.DisplayMode = labels ? .iconAndLabel : .iconOnly
        let style: NSWindow.ToolbarStyle = compact ? .unifiedCompact : .unified
        DispatchQueue.main.async {
            guard let w = v.window else { return }
            if w.toolbar?.displayMode != mode { w.toolbar?.displayMode = mode }
            if w.toolbarStyle != style { w.toolbarStyle = style }
        }
    }
}

/// Opens the Settings window (the SwiftUI Settings scene).
@MainActor
func openSettings() {
    if let open = AppModel.shared.openSettingsAction {
        open()
    } else {
        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
    }
    NSApp.activate()
}

/// Empty space that moves the window (macOS 15+: WindowDragGesture).
struct WindowDragArea: View {
    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())
            .allowsWindowActivationEvents(true)
    }
}
#endif
