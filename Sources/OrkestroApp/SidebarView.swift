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
        // In the system sidebar (MainView): its material, no background or dividing line of our own.
        // The toolbar sits in the title bar row next to the window buttons.
        VStack(spacing: 0) {
            SidebarToolbar()
                .frame(minHeight: 38)
                .padding(.leading, 70) // room for the window buttons
                .padding(.trailing, 8)
                .background(WindowDragArea())
            TreeView()
        }
        .ignoresSafeArea(.container, edges: .top)
    }
}

/// Toolbar above the tree: the buttons chosen in Settings, in their order; extra ones go to "More".
struct SidebarToolbar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let buttons = model.settings.toolbar.filter { Settings.allToolbarButtons.contains($0) }
        // Sizes as in Orkestro: icon 16/18/20, button 28×26 / 32×30 / 36×34; labels add room.
        let size = model.settings.string("toolbarSize")
        let iconSize: CGFloat = size == "large" ? 20 : size == "medium" ? 18 : 16
        let labels = model.settings.bool("toolbarLabels")
        ViewThatFits(in: .horizontal) {
            row(buttons, iconSize: iconSize, labels: labels)
            row(Array(buttons.prefix(max(buttons.count - 2, 0))), iconSize: iconSize, labels: labels, more: Array(buttons.suffix(2)))
            row(Array(buttons.prefix(max(buttons.count - 4, 0))), iconSize: iconSize, labels: labels, more: Array(buttons.suffix(4)))
            row([], iconSize: iconSize, labels: labels, more: buttons)
        }
    }

    /// The buttons on one glass capsule with dark icons (as in Royal TSX), at the right end.
    private func row(_ shown: [String], iconSize: CGFloat, labels: Bool, more: [String] = []) -> some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                ForEach(shown, id: \.self) { b in
                    Button { run(b) } label: {
                        VStack(spacing: 2) {
                            Image(systemName: Self.icon(b))
                                .symbolVariant(.fill)
                                .font(.system(size: iconSize, weight: .medium))
                            if labels { Text(L.t("toolbarShort.\(b)")).font(.system(size: 10)).lineLimit(1) }
                        }
                        .frame(width: iconSize + 14 + (labels ? 24 : 0), height: iconSize + 12 + (labels ? 14 : 0))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    // The sort button is lit while the manual order is on.
                    .foregroundStyle(b == "sort" && model.settings.sortManual ? Color.accentColor : Color.primary)
                    .opacity(enabled(b) ? 1 : 0.3)
                    .help(L.t("toolbar.\(b)"))
                    .disabled(!enabled(b))
                }
                if !more.isEmpty {
                    Menu {
                        ForEach(more, id: \.self) { b in
                            Button(L.t("toolbar.\(b)")) { run(b) }.disabled(!enabled(b))
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: iconSize, weight: .medium))
                            .foregroundStyle(Color.primary)
                            .frame(width: iconSize + 14, height: iconSize + 12)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(L.t("toolbar.more"))
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            // A light plate under the buttons, on Liquid Glass.
            .background(Capsule().fill(Color(nsColor: .windowBackgroundColor).opacity(0.55)))
            .glassEffect(.regular, in: .capsule)
            .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
    }

    static func icon(_ b: String) -> String {
        switch b {
        case "new-rdp": return "display"
        case "new-ssh": return "apple.terminal"
        case "new-ftp": return "externaldrive.connected.to.line.below"
        case "new-folder": return "folder.badge.plus"
        case "properties": return "pencil"
        case "copy-user": return "person.crop.circle"
        case "copy-pass": return "key"
        case "delete": return "trash"
        case "sort": return "arrow.up.arrow.down"
        case "settings": return "gearshape"
        case "collapse": return "rectangle.compress.vertical"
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
