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
            .background(ToolbarDisplayMode(labels: model.settings.bool("toolbarLabels")))
    }
}

/// Toolbar buttons chosen in Settings, in their order. macOS puts the ones that don't fit into »;
/// the size is the system's (the size setting doesn't apply here). Not checked on a Mac.
struct SidebarToolbar: ToolbarContent {
    let model: AppModel

    var body: some ToolbarContent {
        let buttons = model.settings.toolbar.filter { OrkestroCore.Settings.allToolbarButtons.contains($0) }
        // Thin outlines in one style, the toolbar's own grey.
        ToolbarItemGroup(placement: .automatic) {
            ForEach(buttons, id: \.self) { b in
                if b == "sort" {
                    // Lit while the manual order is on.
                    Toggle(isOn: Binding(get: { model.settings.sortManual },
                                         set: { on in model.updateSettings { $0.set("sort", on ? "manual" : "az") } })) {
                        Label { Text(L.t("toolbarShort.\(b)")) } icon: { Self.image(b) }
                    }
                    .toggleStyle(.button)
                    .help(L.t("toolbar.\(b)"))
                } else {
                    Button { run(b) } label: {
                        Label { Text(L.t("toolbarShort.\(b)")) } icon: { Self.image(b) }
                    }
                    .help(L.t("toolbar.\(b)"))
                    .disabled(!enabled(b))
                }
            }
        }
    }

    /// Orkestro's toolbar icons (Lucide, 1.6 px lines) as template images, 20 pt — drawn in the
    /// toolbar's own grey. Falls back to the SF Symbol if the file is missing.
    static func image(_ b: String) -> Image {
        if let url = Bundle.main.url(forResource: lucide(b), withExtension: "pdf", subdirectory: "Toolbar"),
           let img = NSImage(contentsOf: url) {
            img.size = NSSize(width: 20, height: 20)
            img.isTemplate = true
            return Image(nsImage: img)
        }
        return Image(systemName: icon(b))
    }

    static func lucide(_ b: String) -> String {
        switch b {
        case "new-rdp": return "monitor"
        case "new-ssh": return "square-terminal"
        case "new-ftp": return "hard-drive"
        case "new-folder": return "folder"
        case "properties": return "pencil"
        case "copy-user": return "user"
        case "copy-pass": return "key-round"
        case "delete": return "trash-2"
        case "sort": return "arrow-down-a-z"
        case "settings": return "settings"
        default: return "folder-minus"
        }
    }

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

/// Icons only, or icons with labels under them (the toolbar's display mode).
struct ToolbarDisplayMode: NSViewRepresentable {
    let labels: Bool

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ v: NSView, context: Context) {
        let mode: NSToolbar.DisplayMode = labels ? .iconAndLabel : .iconOnly
        DispatchQueue.main.async { v.window?.toolbar?.displayMode = mode }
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
