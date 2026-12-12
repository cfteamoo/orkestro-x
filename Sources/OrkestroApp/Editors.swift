#if os(macOS)
import AppKit
import OrkestroCore
import SwiftUI

// Connection and folder properties, laid out as Orkestro's dialogs (ui.tsx Card / Row): a white
// window, light grey cards (the owner's choice); in each row the label (and its hint) on the left and a 288 pt column of
// controls on the right (22 pt left of it are kept for the ↺ of a field with its own value); copy and show buttons inside the fields; thin lines between rows.

/// Dialog colours, light and dark: white window, grey cards, white fields.
enum DialogColors {
    static let group = dynamic(light: 0xFFFFFF, dark: 0x1E1E1E)
    static let card = dynamic(light: 0xF2F2F4, dark: 0x2C2C2E)
    static let field = dynamic(light: 0xFFFFFF, dark: 0x3A3A3C)
    static let fieldBorder = Color.primary.opacity(0.15)
    static let cardBorder = Color.primary.opacity(0.08)
    static let separator = Color.primary.opacity(0.1)
    /// The outline of a tab (soft: the owner's variant 6).
    static let tabBorder = dynamic(light: 0xD1D1D6, dark: 0x3A3A3C)
    /// The strip behind the tabs. Light theme: the colour of the set chosen in Settings →
    /// Appearance → Tabs → Colors. Dark theme: the system's window background as measured on
    /// the owner's Mac, whatever the set.
    static func tabStrip(_ colors: TabColors) -> Color {
        lightFrom(colors.strip, dark: 0x1E1E1E)
    }
    /// The background of Home and of the screens a tab shows before and after a session
    /// (connecting, "Session ended"). Light theme: the strip's colour (the owner's wish, 0.73),
    /// so the strip and the page below it are one colour. Dark theme: the grey of 0.56.
    static func page(_ colors: TabColors) -> Color {
        lightFrom(colors.strip, dark: 0x252527)
    }
    /// The active tab's sides in the light theme (0.73, the owner's choice of the mock-ups): the
    /// colour of the long line under the strip (the system separator, about 10 % black) laid
    /// over the strip's colour, so both lines are one grey on every set (0.74; 0.73 drew 22 %
    /// black over the white tab, which was darker).
    static func tabActiveSide(_ colors: TabColors) -> Color {
        let strip = NSColor(Color(hex: colors.strip) ?? .white).usingColorSpace(.sRGB) ?? .white
        let line = NSColor.separatorColor.usingColorSpace(.sRGB) ?? NSColor(white: 0, alpha: 0.1)
        let a = line.alphaComponent
        func mix(_ s: CGFloat, _ l: CGFloat) -> CGFloat { l * a + s * (1 - a) }
        return Color(nsColor: NSColor(srgbRed: mix(strip.redComponent, line.redComponent),
                                      green: mix(strip.greenComponent, line.greenComponent),
                                      blue: mix(strip.blueComponent, line.blueComponent), alpha: 1))
    }

    /// Compact tab size: the capsule that holds the tabs, its 0.5-pt border and the short lines
    /// between tabs, as measured in Finder and TextEdit (macOS 26, light theme). A set without
    /// a capsule colour gives the capsule the strip's colour.
    static func compactBar(_ colors: TabColors) -> Color {
        lightFrom(colors.bar ?? colors.strip, dark: 0x2C2C2E)
    }
    static func compactBarBorder(_ colors: TabColors) -> Color {
        lightFrom(colors.barBorder ?? "#DCDCDC", dark: 0x3A3A3C)
    }
    static let compactSeparator = dynamic(light: 0xCCCCCC, dark: 0x48484A)

    private static func lightFrom(_ hex: String, dark: UInt32) -> Color {
        let light = NSColor(Color(hex: hex) ?? .white)
        return Color(nsColor: NSColor(name: nil) { a in
            a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(srgbRed: CGFloat(dark >> 16 & 0xFF) / 255, green: CGFloat(dark >> 8 & 0xFF) / 255,
                          blue: CGFloat(dark & 0xFF) / 255, alpha: 1)
                : light
        })
    }
    /// The active tab in the dark theme: a lighter grey on the strip. In the light theme the
    /// active tab has the colour of the chosen set (TabBackgrounds).
    static let tabSelected = dynamic(light: 0xFFFFFF, dark: 0x58585C)
    /// The thin outline of the active rounded tab in the dark theme. In the light theme only
    /// the "accent" set has an outline, in the accent colour (TabBackgrounds).
    static let tabSelectedOutline = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.12) : NSColor.clear
    })
    /// Names in the tree and on tabs at high contrast: pure black / white, as in Orkestro
    /// (--text). The system label colour is 85 % black and looked grey next to Royal TSX.
    static let strongText = dynamic(light: 0x000000, dark: 0xFFFFFF)
    /// Cards and messages at the lower right: almost opaque, as in Orkestro, so they read the
    /// same over a black terminal, a Windows desktop or Home.
    static let notice = dynamic(light: 0xFFFFFF, dark: 0x2C2C2E).opacity(0.96)

    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { a in
            let v = a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255,
                           blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        })
    }
}

/// Width of the controls column.
private let controlWidth: CGFloat = 288
/// Left of the controls column, in every row, there is room for the ↺ that puts a field back to
/// "Default" (ResetArrow): the fields keep one left edge whether the arrow shows or not.
/// (Controls and this room together are as wide as the controls column was before: 310.)
private let resetSlot: CGFloat = 22

/// A card: optional title and hint above it, rows inside with lines between them.
struct EditorCard<Content: View>: View {
    var title: String?
    var hint: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                Text(title).font(.system(size: 13, weight: .semibold)).padding(.horizontal, 4).padding(.bottom, 2)
            }
            if let hint {
                Text(hint).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4).padding(.bottom, 8)
            }
            VStack(spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(rows.indices, id: \.self) { i in
                        if i > 0 { Rectangle().fill(DialogColors.separator).frame(height: 0.5) }
                        rows[i]
                    }
                }
            }
            .background(DialogColors.card)
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(DialogColors.cardBorder, lineWidth: 0.5))
        }
        .padding(.bottom, 20)
    }
}

/// One row: the label on the left, the hint (wrapped) under the whole row, the controls in a fixed column on the right
/// (`end`: at the column's right end — buttons, switches, the port).
struct EditorRow<Field: View>: View {
    let label: String
    var hint: String?
    var hintColor: Color = .secondary
    var end = false
    @ViewBuilder var field: Field

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 16 + resetSlot) {
                Text(label)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) { field }
                    .frame(width: controlWidth, alignment: end ? .trailing : .leading)
            }
            // Under the whole row, wrapped — as in Settings.
            if let hint {
                Text(hint).font(.system(size: 11)).foregroundStyle(hintColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(minHeight: 38)
    }
}

/// A text field drawn as Orkestro's: white box, 1 pt border, accent ring when focused; icon
/// buttons sit inside it at the right end and the text stops before them.
struct MacField<Actions: View>: View {
    let placeholder: String
    @Binding var text: String
    var secure = false
    var width: CGFloat?
    var actionsCount = 0
    @ViewBuilder var actions: Actions
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if secure {
                SecureField("", text: $text, prompt: Text(placeholder))
            } else {
                TextField("", text: $text, prompt: Text(placeholder))
            }
        }
        .textFieldStyle(.plain)
        .focused($focused)
        .padding(.leading, 7)
        .padding(.trailing, actionsCount > 0 ? CGFloat(actionsCount * 24 + 8) : 7)
        .frame(height: 24)
        .frame(width: width)
        .frame(maxWidth: width == nil ? .infinity : nil)
        .background(RoundedRectangle(cornerRadius: 6).fill(DialogColors.field))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(focused ? Color.accentColor : DialogColors.fieldBorder, lineWidth: 1))
        .background(RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor.opacity(focused ? 0.3 : 0), lineWidth: 3).padding(-2))
        .overlay(alignment: .trailing) {
            HStack(spacing: 0) { actions }.padding(.trailing, 3)
        }
    }
}

extension MacField where Actions == EmptyView {
    init(placeholder: String, text: Binding<String>, secure: Bool = false, width: CGFloat? = nil) {
        self.init(placeholder: placeholder, text: text, secure: secure, width: width, actionsCount: 0) { EmptyView() }
    }
}

/// A small grey icon button inside a field.
struct IconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12))
                .frame(width: 24, height: 22)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(hover ? 0.06 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .onHover { hover = $0 }
        .help(help)
    }
}

/// A pop-up drawn like the fields (Orkestro's Select): the whole controls column wide, white box,
/// the chosen item and ⌃⌄ on the right — every pop-up in a dialog has the same width.
struct MacSelect<Value: Hashable>: View {
    /// (value, label) pairs.
    let options: [(Value, String)]
    @Binding var value: Value
    /// The chosen item in grey: it is the inherited "Default (…)", not a value set here.
    var dimmed = false
    @State private var hover = false

    var body: some View {
        Menu {
            ForEach(options.indices, id: \.self) { i in
                Button {
                    value = options[i].0
                } label: {
                    if options[i].0 == value { Label(options[i].1, systemImage: "checkmark") } else { Text(options[i].1) }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(options.first { $0.0 == value }?.1 ?? "")
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(dimmed ? Color.secondary : Color.primary)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 7)
            .frame(height: 24)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 6).fill(DialogColors.field))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(hover ? Color.primary.opacity(0.25) : DialogColors.fieldBorder, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .frame(width: controlWidth)
        .onHover { hover = $0 }
    }
}

/// ↺ left of a field that has its own value: a click puts it back to "Default" (as in Orkestro
/// Classic). It stands in the room kept for it left of the controls column (`resetSlot`), so the
/// field does not move; without an own value the room is empty.
struct ResetArrow: View {
    let shown: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Group {
            if shown {
                Button(action: action) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(hover ? Color.primary : Color.secondary)
                        .frame(width: resetSlot, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hover = $0 }
                .help(L.t("common.resetToDefault"))
                .accessibilityLabel(L.t("common.resetToDefault"))
            } else {
                Color.clear.frame(width: resetSlot, height: 24)
            }
        }
    }
}

/// A field with a "Default (…)" choice and its ↺: the arrow is drawn left of the controls column.
private struct WithReset<Field: View>: View {
    let own: Bool
    let reset: () -> Void
    @ViewBuilder var field: Field

    var body: some View {
        HStack(spacing: 0) {
            ResetArrow(shown: own, action: reset)
            field
        }
        .padding(.leading, -resetSlot)
    }
}

/// Three-state override: follow the global setting, or on / off here.
struct OverridePicker: View {
    let global: Bool
    @Binding var value: Bool?

    var body: some View {
        WithReset(own: value != nil, reset: { value = nil }) {
            MacSelect(options: [(Bool?.none, L.t("common.default", global ? L.t("common.on") : L.t("common.off"))),
                                (Bool?.some(true), L.t("common.on")),
                                (Bool?.some(false), L.t("common.off"))],
                      value: $value, dimmed: value == nil)
        }
    }
}

/// A string option where nil = "Default (…)".
struct OptionPicker: View {
    let globalLabel: String
    let options: [(value: String, label: String)]
    @Binding var value: String?

    var body: some View {
        let items: [(String?, String)] = [(nil, L.t("common.default", globalLabel))] + options.map { (Optional($0.value), $0.label) }
        WithReset(own: value != nil, reset: { value = nil }) {
            MacSelect(options: items, value: $value, dimmed: value == nil)
        }
    }
}

/// "Remembered <date> · Forget" for a server whose certificate or key was accepted for good.
struct RememberedRow: View {
    @Environment(AppModel.self) private var model
    let kind: TrustEntry.Kind
    let host: String
    let port: Int
    @State private var tick = 0

    var body: some View {
        let entry = model.store.trust().first { $0.kind == kind && $0.host.lowercased() == host.lowercased() && $0.port == port }
        if let e = entry, !host.isEmpty {
            let _ = tick
            EditorRow(label: L.t("conn.remembered", Self.date(e.savedAt)), hint: e.fingerprint, end: true) {
                Button(L.t("conn.forget")) {
                    let rest = model.store.trust().filter { !($0.kind == kind && $0.host.lowercased() == host.lowercased() && $0.port == port) }
                    do {
                        try model.store.save(trust: rest)
                    } catch {
                        model.toast(L.t("trust.notSaved", model.message(error)), tone: .error, sticky: true)
                    }
                    tick += 1
                }
            }
        }
    }

    static func date(_ iso: String) -> String {
        guard let d = ISO8601DateFormatter().date(from: iso) else { return iso }
        return d.formatted(Date.FormatStyle(date: .numeric, time: .omitted).locale(Locale(identifier: L.lang == .ru ? "ru_RU" : "en_GB")))
    }
}

struct ConnectionEditor: View {
    @Environment(AppModel.self) private var model
    @State var node: Node
    @State private var showPassword = false
    @State private var portText = ""
    @State private var tab = Tab.general

    enum Tab: Hashable { case general, login, display, keyboard, vpn }

    /// Orkestro's order: General, Login, Display, Keyboard (RDP), VPN.
    private var tabs: [(Tab, String)] {
        var t: [(Tab, String)] = [(.general, L.t("conn.tabs.general")), (.login, L.t("conn.tabs.login"))]
        if node.kind == .rdp { t += [(.display, L.t("conn.tabs.display")), (.keyboard, L.t("conn.tabs.keyboard"))] }
        t.append((.vpn, L.t("conn.tabs.vpn")))
        return t
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header: the kind's icon, the name, the protocol under it.
            HStack(spacing: 12) {
                Image(systemName: symbol(for: node.kind))
                    .font(.system(size: 24))
                    .foregroundStyle(treeIconColor(model.settings, node.kind))
                    .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    Text(kindLabel).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)
            Picker("", selection: $tab) {
                ForEach(tabs, id: \.0) { t in Text(t.1).tag(t.0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.bottom, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch tab {
                    case .general: general
                    case .login: login
                    case .display: RdpDisplayForm(node: $node)
                    case .keyboard: RdpKeyboardForm(node: $node)
                    case .vpn: VpnForm(node: $node)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 4)
            }
            HStack {
                Spacer()
                Button(L.t("common.cancel")) { model.cancelEditing() }
                    .keyboardShortcut(.cancelAction)
                Button(L.t("common.save")) { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(node.host.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .frame(width: 600, height: 560)
        .background(DialogColors.group)
        .onAppear { portText = String(node.port) }
    }

    private var kindLabel: String {
        switch node.kind {
        case .rdp: return "Remote Desktop"
        case .ssh: return "SSH"
        default: return node.encryption == .sftp ? "SFTP" : node.encryption == .none ? "FTP" : "FTPS"
        }
    }

    /// The password as it is now: what was typed (or revealed), else the saved one.
    private func currentPassword() -> String {
        if model.editingPasswordChanged { return model.editingPassword }
        guard let secret = node.password else { return "" }
        return (try? model.store.decrypt(secret)) ?? ""
    }

    /// Show / hide: showing puts the saved password into the field (it is then what gets saved).
    private func toggleReveal() {
        if !showPassword && !model.editingPasswordChanged && node.hasPassword {
            model.editingPassword = currentPassword()
            model.editingPasswordChanged = true
        }
        showPassword.toggle()
    }

    private var title: String {
        if !model.editingIsNew { return node.name }
        switch node.kind {
        case .rdp: return L.t("conn.newRdp")
        case .ssh: return L.t("conn.newSsh")
        default: return L.t("conn.newFtp")
        }
    }

    private func save() {
        if let p = Int(portText.trimmingCharacters(in: .whitespaces)), (1...65535).contains(p) { node.port = p }
        model.commitEditing(node)
    }

    private var general: some View {
        EditorCard {
            EditorRow(label: L.t("conn.name")) {
                MacField(placeholder: L.t("conn.namePlaceholder"), text: $node.name)
            }
            EditorRow(label: L.t("conn.address"), hint: L.t("conn.addressHint")) {
                MacField(placeholder: "server.local",
                         text: Binding(get: { node.host }, set: { node.host = $0.trimmingCharacters(in: .whitespaces) }),
                         actionsCount: 1) {
                    IconButton(symbol: "doc.on.doc", help: L.t("conn.copyAddress")) { model.copyText(node.host, what: L.t("conn.addressWhat")) }
                }
            }
            EditorRow(label: L.t("conn.port"), end: true) {
                MacField(placeholder: String(node.defaultPort), text: $portText, width: 90)
            }
            if node.kind == .ftp {
                EditorRow(label: L.t("conn.encryption"), hint: node.encryption == .none ? L.t("conn.plainWarn") : nil, hintColor: .orange) {
                    MacSelect(options: FtpEncryption.allCases.map { ($0, L.t("conn.encryptions.\($0.rawValue)")) },
                              value: Binding(get: { node.encryption }, set: { e in
                                  // The standard port follows the protocol when it was the standard one.
                                  if Int(portText) == node.encryption.defaultPort { portText = String(e.defaultPort) }
                                  node.encryption = e
                              }))
                }
                EditorRow(label: L.t("conn.startDir")) {
                    MacField(placeholder: L.t("conn.startDirPlaceholder"), text: $node.startDir)
                }
            }
            if node.kind == .ssh {
                EditorRow(label: L.t("conn.termTheme")) {
                    OptionPicker(globalLabel: L.t("settings.termThemes.\(model.settings.string("terminalTheme"))"),
                                 options: TermTheme.allCases.map { ($0.rawValue, L.t("settings.termThemes.\($0.rawValue)")) },
                                 value: Binding(get: { node.option("termTheme") }, set: { node.setOption("termTheme", $0) }))
                }
            }
        }
    }

    @ViewBuilder
    private var login: some View {
        EditorCard(hint: L.t("conn.loginHint")) {
            EditorRow(label: L.t("conn.user"),
                      hint: node.kind == .ftp && node.encryption != .sftp && node.username.isEmpty ? L.t("conn.anonymousHint") : nil) {
                MacField(placeholder: userPlaceholder, text: $node.username, actionsCount: 1) {
                    IconButton(symbol: "doc.on.doc", help: L.t("conn.copyUser")) { model.copyText(node.username, what: L.t("conn.userWhat")) }
                }
            }
            if node.kind == .rdp {
                EditorRow(label: L.t("conn.domain"), hint: L.t("conn.domainHint")) {
                    MacField(placeholder: "", text: $node.domain)
                }
            }
            EditorRow(label: L.t("conn.password"), hint: passwordState) {
                MacField(placeholder: node.hasPassword && !model.editingPasswordChanged ? "••••••••" : "",
                         text: Binding(get: { model.editingPassword }, set: {
                             model.editingPassword = $0
                             model.editingPasswordChanged = true
                         }), secure: !showPassword, actionsCount: 2) {
                    IconButton(symbol: showPassword ? "eye.slash" : "eye", help: showPassword ? L.t("conn.hidePw") : L.t("conn.showPw")) {
                        toggleReveal()
                    }
                    IconButton(symbol: "doc.on.doc", help: L.t("conn.copyPw")) { model.copyPasswordText(currentPassword()) }
                }
            }
        }
        // Security of the server identity (and NLA / console for RDP).
        if node.kind == .rdp {
            EditorCard(title: L.t("settings.sections.security")) {
                EditorRow(label: L.t("settings.certCheck"), hint: L.t("settings.certCheckHint")) {
                    OverridePicker(global: model.settings.bool("rdpCertCheck"),
                                   value: Binding(get: { node.onOff("certCheck") }, set: { node.setOnOff("certCheck", $0) }))
                }
                RememberedRow(kind: .tls, host: node.host, port: node.port)
                EditorRow(label: L.t("settings.nla"), hint: L.t("settings.nlaHint")) {
                    OverridePicker(global: model.settings.bool("rdpNla"),
                                   value: Binding(get: { node.onOff("nla") }, set: { node.setOnOff("nla", $0) }))
                }
                EditorRow(label: L.t("conn.console"), hint: L.t("conn.consoleHint"), end: true) {
                    Toggle("", isOn: Binding(get: { node.raw["console"]?.boolValue ?? false },
                                             set: { node.raw["console"] = $0 ? .bool(true) : nil }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }
        } else if node.kind == .ssh || (node.kind == .ftp && node.encryption == .sftp) {
            EditorCard(title: L.t("settings.sections.security")) {
                EditorRow(label: L.t("settings.hostKeyCheck"), hint: L.t("settings.hostKeyCheckHint")) {
                    OverridePicker(global: model.settings.bool("sshHostKeyCheck"),
                                   value: Binding(get: { node.onOff("hostKeyCheck") }, set: { node.setOnOff("hostKeyCheck", $0) }))
                }
                RememberedRow(kind: .ssh, host: node.host, port: node.port)
            }
        } else if node.kind == .ftp && (node.encryption == .explicit || node.encryption == .implicit) {
            EditorCard(title: L.t("settings.sections.security")) {
                EditorRow(label: L.t("settings.certCheck"), hint: L.t("settings.ftpsCertCheckHint")) {
                    OverridePicker(global: model.settings.bool("ftpsCertCheck"),
                                   value: Binding(get: { node.onOff("certCheck") }, set: { node.setOnOff("certCheck", $0) }))
                }
                RememberedRow(kind: .tls, host: node.host, port: node.port)
            }
        }
    }

    private var userPlaceholder: String {
        switch node.kind {
        case .rdp: return L.t("conn.userPlaceholderRdp")
        case .ftp: return node.encryption == .sftp ? "root" : "anonymous"
        default: return "root"
        }
    }

    private var passwordState: String? {
        if model.editingPasswordChanged {
            return model.editingPassword.isEmpty && node.hasPassword ? L.t("conn.pwWillDelete") : nil
        }
        return node.hasPassword ? L.t("conn.pwSaved") : L.t("conn.pwNotSaved")
    }
}

/// VPN choice of a connection: follow the folder, none, or its own service.
struct VpnForm: View {
    @Environment(AppModel.self) private var model
    @Binding var node: Node

    var body: some View {
        let folderVpn = folderVpnName
        EditorCard(hint: L.t("conn.vpnHint")) {
            EditorRow(label: "VPN") {
                MacSelect(options: [(VpnMode.folder, L.t("conn.vpnFolder", folderVpn?.vpnShown ?? "—")),
                                    (VpnMode.none, L.t("conn.vpnNone")),
                                    (VpnMode.custom, L.t("conn.vpnCustom"))],
                          value: Binding(get: { node.vpnMode }, set: { node.vpnMode = $0 }))
            }
            if node.vpnMode == .custom {
                VpnServiceRow(value: Binding(get: { node.vpn }, set: { node.vpn = $0 }))
            }
        }
    }

    private var folderVpnName: String? {
        var copy = node
        copy.vpnMode = .folder
        var nodes = model.nodes.filter { $0.id != node.id }
        nodes.append(copy)
        return Tree.vpn(for: copy, in: nodes)
    }
}

/// The VPN service row: the services macOS knows, the saved one even if it's gone.
struct VpnServiceRow: View {
    @Binding var value: String?
    /// The "nothing chosen" item: "Choose…" for a connection, "No VPN" for a folder.
    var emptyLabel = L.t("conn.choose")
    /// One more item after the empty one (a folder's "No VPN"): its value and label.
    var noneItem: (value: String, label: String)?
    let vpn = VpnController.shared

    var body: some View {
        let names = vpn.services.map(\.name)
        EditorRow(label: L.t("conn.vpnService"), hint: names.isEmpty && vpn.servicesLoaded ? L.t("conn.noVpns") : nil) {
            MacSelect(options: items(names), value: $value)
        }
        .onAppear { vpn.loadServices() }
    }

    private func items(_ names: [String]) -> [(String?, String)] {
        var out: [(String?, String)] = [(nil, emptyLabel)]
        if let noneItem { out.append((noneItem.value, noneItem.label)) }
        // Until the list has come once, the stored name is shown as it is (the field flashed
        // "not found" for a moment when the sheet opened).
        if let v = value, v != noneItem?.value, !names.contains(v) { out.append((v, vpn.servicesLoaded ? L.t("conn.notFound", v.vpnShown) : v.vpnShown)) }
        out += names.map { (Optional($0), $0.vpnShown) }
        return out
    }
}

struct RdpDisplayForm: View {
    @Environment(AppModel.self) private var model
    @Binding var node: Node

    var body: some View {
        let s = model.settings
        VStack(alignment: .leading, spacing: 0) {
            EditorCard(title: L.t("settings.graphics")) {
                GfxRow(node: $node)
            }
            EditorCard(title: L.t("settings.display")) {
                EditorRow(label: L.t("settings.highDpi")) {
                    OverridePicker(global: s.bool("rdpHighDpi"),
                                   value: Binding(get: { node.onOff("highDpi") }, set: { node.setOnOff("highDpi", $0) }))
                }
                EditorRow(label: L.t("settings.resolution")) {
                    OptionPicker(globalLabel: resolutionLabel(s.string("rdpResolution")),
                                 options: RdpResolution.allCases.map { ($0.rawValue, resolutionLabel($0.rawValue)) },
                                 value: Binding(get: { node.option("resolution") }, set: { node.setOption("resolution", $0) }))
                }
                EditorRow(label: L.t("settings.zoom")) {
                    OptionPicker(globalLabel: "\(s.int("rdpZoom"))%",
                                 options: rdpZooms.map { (String($0), "\($0)%") },
                                 value: Binding(get: { node.raw["zoom"]?.intValue.map(String.init) },
                                                set: { node.raw["zoom"] = $0.flatMap(Int.init).map { .number(Double($0)) } }))
                }
                EditorRow(label: L.t("settings.colorDepth")) {
                    OptionPicker(globalLabel: L.t("settings.depth", s.int("rdpColorDepth")),
                                 options: rdpColorDepths.map { (String($0), L.t("settings.depth", $0)) },
                                 value: Binding(get: { node.raw["colorDepth"]?.intValue.map(String.init) },
                                                set: { node.raw["colorDepth"] = $0.flatMap(Int.init).map { .number(Double($0)) } }))
                }
            }
            EditorCard(title: L.t("settings.clipSound")) {
                EditorRow(label: L.t("settings.clipboard")) {
                    OverridePicker(global: s.bool("rdpClipboard"),
                                   value: Binding(get: { node.onOff("clipboard") }, set: { node.setOnOff("clipboard", $0) }))
                }
                EditorRow(label: L.t("settings.sound")) {
                    OptionPicker(globalLabel: L.t("settings.sounds.\(s.string("rdpSound"))"),
                                 options: RdpSound.allCases.map { ($0.rawValue, L.t("settings.sounds.\($0.rawValue)")) },
                                 value: Binding(get: { node.option("sound") }, set: { node.setOption("sound", $0) }))
                }
            }
            EditorCard(title: L.t("settings.performance")) {
                ForEach(PerfKey.allCases, id: \.self) { k in
                    EditorRow(label: L.t("settings.perf.\(k.rawValue)")) {
                        OverridePicker(global: s.perf(k),
                                       value: Binding(get: { node.raw["perf"]?[k.rawValue]?.stringValue.map { $0 == "on" } },
                                                      set: { v in
                                                          var m = node.raw["perf"]?.objectValue ?? [:]
                                                          m[k.rawValue] = v.map { .string($0 ? "on" : "off") }
                                                          node.raw["perf"] = m.isEmpty ? nil : .object(m)
                                                      }))
                    }
                }
            }
        }
    }
}

func resolutionLabel(_ r: String) -> String {
    r == "window" ? L.t("settings.matchWindow") : r.replacingOccurrences(of: "x", with: " × ")
}

/// Graphics mode with inheritance from the folders above (or the global setting).
struct GfxRow: View {
    @Environment(AppModel.self) private var model
    @Binding var node: Node

    var body: some View {
        let global = model.settings.string("rdpGfx")
        let inherited = node.parentId.map { p in
            Tree.inherited(model.nodes, id: p, global: global) { $0.option("gfx") }.value
        } ?? global
        EditorRow(label: L.t("settings.graphicsMode")) {
            OptionPicker(globalLabel: L.t("settings.gfx.\(inherited)"),
                         options: GfxMode.allCases.map { ($0.rawValue, L.t("settings.gfx.\($0.rawValue)")) },
                         value: Binding(get: { node.option("gfx") }, set: { node.setOption("gfx", $0) }))
        }
    }
}

struct RdpKeyboardForm: View {
    @Environment(AppModel.self) private var model
    @Binding var node: Node

    var body: some View {
        let s = model.settings
        VStack(alignment: .leading, spacing: 0) {
            EditorCard(title: L.t("settings.rdpInput"), hint: L.t("settings.rdpInputHint")) {
                EditorRow(label: L.t("settings.rdpInput")) {
                    OptionPicker(globalLabel: L.t("settings.rdpInputs.\(s.string("rdpInput"))"),
                                 options: RdpInputMode.allCases.map { ($0.rawValue, L.t("settings.rdpInputs.\($0.rawValue)")) },
                                 value: Binding(get: { node.option("input") }, set: { node.setOption("input", $0) }))
                }
            }
            EditorCard(hint: L.t("conn.keyboardHint")) {
                ForEach(ModKey.allCases, id: \.self) { k in
                    EditorRow(label: L.t("settings.mods.\(k.rawValue)")) {
                        OptionPicker(globalLabel: L.t("settings.modTargets.\(s.mod(k).rawValue)"),
                                     options: ModTarget.allCases.map { ($0.rawValue, L.t("settings.modTargets.\($0.rawValue)")) },
                                     value: Binding(get: { node.raw["mods"]?[k.rawValue]?.stringValue },
                                                    set: { v in
                                                        var m = node.raw["mods"]?.objectValue ?? [:]
                                                        m[k.rawValue] = v.map { .string($0) }
                                                        node.raw["mods"] = m.isEmpty ? nil : .object(m)
                                                    }))
                    }
                }
            }
        }
    }
}

struct FolderEditor: View {
    @Environment(AppModel.self) private var model
    @State var node: Node
    /// The "No VPN" item of the list; not a name a VPN service can have.
    private static let noVpn = "\u{1}none"

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "folder")
                    .font(.system(size: 24))
                    .foregroundStyle(treeIconColor(model.settings, .folder))
                    .frame(width: 30, height: 30)
                Text(node.name.isEmpty ? L.t("tree.newFolderName") : node.name)
                    .font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    EditorCard {
                        EditorRow(label: L.t("conn.name")) {
                            MacField(placeholder: L.t("tree.newFolderName"), text: $node.name)
                        }
                    }
                    EditorCard(title: "VPN", hint: L.t("folder.vpnHint")) {
                        if node.parentId == nil {
                            VpnServiceRow(value: Binding(get: { node.vpn }, set: { node.vpn = $0 }), emptyLabel: L.t("conn.vpnNone"))
                        } else {
                            // A folder inside another one: nothing chosen means the VPN of the
                            // folder above (shown in the item), and "No VPN" is a choice of its own.
                            let above = Tree.vpnAbove(node, in: model.nodes)
                            VpnServiceRow(
                                value: Binding(
                                    get: { node.folderWithoutVpn ? Self.noVpn : node.vpn },
                                    set: { v in
                                        if v == Self.noVpn {
                                            node.vpn = nil
                                            node.folderWithoutVpn = true
                                        } else {
                                            node.folderWithoutVpn = false
                                            node.vpn = v
                                        }
                                    }),
                                emptyLabel: L.t("folder.vpnAbove", above?.vpnShown ?? L.t("folder.vpnAboveNone")),
                                noneItem: (Self.noVpn, L.t("conn.vpnNone")))
                        }
                    }
                    EditorCard(title: "RDP", hint: L.t("folder.rdpHint")) {
                        GfxRow(node: $node)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 4)
            }
            HStack {
                Spacer()
                Button(L.t("common.cancel")) { model.cancelEditing() }.keyboardShortcut(.cancelAction)
                Button(L.t("common.save")) { model.commitEditing(node) }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .frame(width: 560, height: 420)
        .background(DialogColors.group)
    }
}
#endif
