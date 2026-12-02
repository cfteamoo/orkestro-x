#if os(macOS)
import AppKit
import OrkestroCore
import SwiftUI

/// Three-state override: follow the global setting, or on / off for this connection.
struct OverridePicker: View {
    let title: String
    let global: Bool
    @Binding var value: Bool?

    var body: some View {
        Picker(title, selection: $value) {
            Text(L.t("common.default", global ? L.t("common.on") : L.t("common.off"))).tag(Bool?.none)
            Text(L.t("common.on")).tag(Bool?.some(true))
            Text(L.t("common.off")).tag(Bool?.some(false))
        }
    }
}

/// Picker over a string option where nil = "Default (global)".
struct OptionPicker: View {
    let title: String
    let globalLabel: String
    let options: [(value: String, label: String)]
    @Binding var value: String?

    var body: some View {
        Picker(title, selection: $value) {
            Text(L.t("common.default", globalLabel)).tag(String?.none)
            ForEach(options, id: \.value) { o in Text(o.label).tag(String?.some(o.value)) }
        }
    }
}

struct ConnectionEditor: View {
    @Environment(AppModel.self) private var model
    @State var node: Node
    @State private var showPassword = false
    @State private var portText = ""

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            Text(title).font(.headline).padding(.top, 16)
            TabView {
                general.tabItem { Text(L.t("conn.tabs.general")) }
                login.tabItem { Text(L.t("conn.tabs.login")) }
                vpn.tabItem { Text(L.t("conn.tabs.vpn")) }
                if node.kind == .rdp {
                    RdpDisplayForm(node: $node).tabItem { Text(L.t("conn.tabs.display")) }
                    RdpKeyboardForm(node: $node).tabItem { Text(L.t("conn.tabs.keyboard")) }
                }
            }
            .padding(12)
            HStack {
                Spacer()
                Button(L.t("common.cancel")) { model.cancelEditing() }
                    .keyboardShortcut(.cancelAction)
                Button(L.t("common.save")) { save() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding([.horizontal, .bottom], 16)
        }
        .frame(width: 560, height: 520)
        .onAppear { portText = String(node.port) }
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
        // "DOMAIN\user" in the username field fills the domain (RDP).
        if node.kind == .rdp, node.domain.isEmpty, let r = node.username.range(of: "\\") {
            node.domain = String(node.username[..<r.lowerBound])
            node.username = String(node.username[r.upperBound...])
        }
        model.commitEditing(node)
    }

    private var general: some View {
        Form {
            TextField(L.t("conn.name"), text: $node.name, prompt: Text(L.t("conn.namePlaceholder")))
            TextField(L.t("conn.address"), text: $node.host, prompt: Text(L.t("conn.addressHint")))
            if node.kind == .ftp {
                Picker(L.t("conn.encryption"), selection: Binding(get: { node.encryption }, set: { e in
                    if node.port == node.encryption.defaultPort { node.port = e.defaultPort; portText = String(e.defaultPort) }
                    node.encryption = e
                })) {
                    ForEach(FtpEncryption.allCases, id: \.self) { e in Text(L.t("conn.encryptions.\(e.rawValue)")).tag(e) }
                }
                if node.encryption == .none { Text(L.t("conn.plainWarn")).font(.caption).foregroundStyle(.orange) }
            }
            TextField(L.t("conn.port"), text: $portText)
            if node.kind == .ftp {
                TextField(L.t("conn.startDir"), text: $node.startDir, prompt: Text(L.t("conn.startDirPlaceholder")))
            }
            if node.kind == .ssh {
                OptionPicker(
                    title: L.t("conn.termTheme"), globalLabel: L.t("settings.termThemes.\(model.settings.string("terminalTheme"))"),
                    options: TermTheme.allCases.map { ($0.rawValue, L.t("settings.termThemes.\($0.rawValue)")) },
                    value: Binding(get: { node.option("termTheme") }, set: { node.setOption("termTheme", $0) }))
            }
            if node.kind == .ssh || (node.kind == .ftp && node.encryption == .sftp) {
                OverridePicker(title: L.t("settings.hostKeyCheck"), global: model.settings.bool("sshHostKeyCheck"),
                               value: Binding(get: { node.onOff("hostKeyCheck") }, set: { node.setOnOff("hostKeyCheck", $0) }))
            }
            if node.kind == .rdp || (node.kind == .ftp && (node.encryption == .explicit || node.encryption == .implicit)) {
                let global = node.kind == .rdp ? model.settings.bool("rdpCertCheck") : model.settings.bool("ftpsCertCheck")
                OverridePicker(title: L.t("settings.certCheck"), global: global,
                               value: Binding(get: { node.onOff("certCheck") }, set: { node.setOnOff("certCheck", $0) }))
            }
        }
        .formStyle(.grouped)
    }

    private var login: some View {
        @Bindable var model = model
        return Form {
            TextField(L.t("conn.user"), text: $node.username,
                      prompt: Text(node.kind == .rdp ? L.t("conn.userPlaceholderRdp") : ""))
            if node.kind == .rdp {
                TextField(L.t("conn.domain"), text: $node.domain, prompt: Text(L.t("conn.domainHint")))
            }
            HStack {
                Group {
                    if showPassword {
                        TextField(L.t("conn.password"), text: $model.editingPassword)
                    } else {
                        SecureField(L.t("conn.password"), text: $model.editingPassword)
                    }
                }
                .onChange(of: model.editingPassword) { model.editingPasswordChanged = true }
                Button { showPassword.toggle() } label: { Image(systemName: showPassword ? "eye.slash" : "eye") }
                    .buttonStyle(.borderless)
                    .help(showPassword ? L.t("conn.hidePw") : L.t("conn.showPw"))
            }
            Text(passwordState).font(.caption).foregroundStyle(.secondary)
            Text(L.t("conn.loginHint")).font(.caption).foregroundStyle(.secondary)
            if node.kind == .ftp && node.encryption != .sftp {
                Text(L.t("conn.anonymousHint")).font(.caption).foregroundStyle(.secondary)
            }
            if node.kind == .rdp {
                Toggle(L.t("conn.console"), isOn: Binding(get: { node.raw["console"]?.boolValue ?? false },
                                                         set: { node.raw["console"] = $0 ? .bool(true) : nil }))
                Text(L.t("conn.consoleHint")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var passwordState: String {
        if model.editingPasswordChanged {
            return model.editingPassword.isEmpty && node.hasPassword ? L.t("conn.pwWillDelete") : ""
        }
        return node.hasPassword ? L.t("conn.pwSaved") : L.t("conn.pwNotSaved")
    }

    private var vpn: some View {
        VpnForm(node: $node)
    }
}

/// VPN choice of a connection: follow the folder, none, or its own service.
struct VpnForm: View {
    @Environment(AppModel.self) private var model
    @Binding var node: Node

    var body: some View {
        let folderVpn = folderVpnName
        Form {
            Picker(L.t("conn.vpnService"), selection: Binding(get: { node.vpnMode }, set: { node.vpnMode = $0 })) {
                Text(folderVpn.map { L.t("conn.vpnFolder", $0) } ?? L.t("conn.vpnFolder", "—")).tag(VpnMode.folder)
                Text(L.t("conn.vpnNone")).tag(VpnMode.none)
                Text(L.t("conn.vpnCustom")).tag(VpnMode.custom)
            }
            .pickerStyle(.radioGroup)
            if node.vpnMode == .custom {
                VpnServicePicker(value: Binding(get: { node.vpn }, set: { node.vpn = $0 }))
            }
            Text(L.t("conn.vpnHint")).font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }

    private var folderVpnName: String? {
        var copy = node
        copy.vpnMode = .folder
        var nodes = model.nodes.filter { $0.id != node.id }
        nodes.append(copy)
        return Tree.vpn(for: copy, in: nodes)
    }
}

struct VpnServicePicker: View {
    @Binding var value: String?
    let vpn = VpnController.shared

    var body: some View {
        let names = vpn.services.map(\.name)
        Picker(L.t("conn.vpnService"), selection: $value) {
            Text("—").tag(String?.none)
            ForEach(names, id: \.self) { n in Text(n).tag(String?.some(n)) }
            if let v = value, !names.contains(v) { Text(L.t("conn.notFound", v)).tag(String?.some(v)) }
        }
        .onAppear { vpn.loadServices() }
        if names.isEmpty { Text(L.t("conn.noVpns")).font(.caption).foregroundStyle(.secondary) }
    }
}

struct RdpDisplayForm: View {
    @Environment(AppModel.self) private var model
    @Binding var node: Node

    var body: some View {
        let s = model.settings
        Form {
            OverridePicker(title: L.t("settings.highDpi"), global: s.bool("rdpHighDpi"),
                           value: Binding(get: { node.onOff("highDpi") }, set: { node.setOnOff("highDpi", $0) }))
            OptionPicker(title: L.t("settings.zoom"), globalLabel: "\(s.int("rdpZoom"))%",
                         options: rdpZooms.map { (String($0), "\($0)%") },
                         value: Binding(get: { node.raw["zoom"]?.intValue.map(String.init) },
                                        set: { node.raw["zoom"] = $0.flatMap(Int.init).map { .number(Double($0)) } }))
            OptionPicker(title: L.t("settings.resolution"), globalLabel: resolutionLabel(s.string("rdpResolution")),
                         options: RdpResolution.allCases.map { ($0.rawValue, resolutionLabel($0.rawValue)) },
                         value: Binding(get: { node.option("resolution") }, set: { node.setOption("resolution", $0) }))
            OptionPicker(title: L.t("settings.colorDepth"), globalLabel: L.t("settings.depth", s.int("rdpColorDepth")),
                         options: rdpColorDepths.map { (String($0), L.t("settings.depth", $0)) },
                         value: Binding(get: { node.raw["colorDepth"]?.intValue.map(String.init) },
                                        set: { node.raw["colorDepth"] = $0.flatMap(Int.init).map { .number(Double($0)) } }))
            GfxPicker(node: $node)
            Section(L.t("settings.performance")) {
                ForEach(PerfKey.allCases, id: \.self) { k in
                    OverridePicker(title: L.t("settings.perf.\(k.rawValue)"), global: s.perf(k),
                                   value: Binding(get: { node.raw["perf"]?[k.rawValue]?.stringValue.map { $0 == "on" } },
                                                  set: { v in
                                                      var m = node.raw["perf"]?.objectValue ?? [:]
                                                      m[k.rawValue] = v.map { .string($0 ? "on" : "off") }
                                                      node.raw["perf"] = m.isEmpty ? nil : .object(m)
                                                  }))
                }
            }
            Section(L.t("settings.clipSound")) {
                OverridePicker(title: L.t("settings.clipboard"), global: s.bool("rdpClipboard"),
                               value: Binding(get: { node.onOff("clipboard") }, set: { node.setOnOff("clipboard", $0) }))
                OptionPicker(title: L.t("settings.sound"), globalLabel: L.t("settings.sounds.\(s.string("rdpSound"))"),
                             options: RdpSound.allCases.map { ($0.rawValue, L.t("settings.sounds.\($0.rawValue)")) },
                             value: Binding(get: { node.option("sound") }, set: { node.setOption("sound", $0) }))
                OverridePicker(title: L.t("settings.nla"), global: s.bool("rdpNla"),
                               value: Binding(get: { node.onOff("nla") }, set: { node.setOnOff("nla", $0) }))
            }
        }
        .formStyle(.grouped)
    }
}

func resolutionLabel(_ r: String) -> String {
    r == "window" ? L.t("settings.matchWindow") : r.replacingOccurrences(of: "x", with: " × ")
}

/// Graphics mode with inheritance from the folders above (or the global setting).
struct GfxPicker: View {
    @Environment(AppModel.self) private var model
    @Binding var node: Node

    var body: some View {
        let global = model.settings.string("rdpGfx")
        let inherited = node.parentId.map { p in
            Tree.inherited(model.nodes, id: p, global: global) { $0.option("gfx") }.value
        } ?? global
        OptionPicker(title: L.t("settings.graphicsMode"), globalLabel: L.t("settings.gfx.\(inherited)"),
                     options: GfxMode.allCases.map { ($0.rawValue, L.t("settings.gfx.\($0.rawValue)")) },
                     value: Binding(get: { node.option("gfx") }, set: { node.setOption("gfx", $0) }))
    }
}

struct RdpKeyboardForm: View {
    @Environment(AppModel.self) private var model
    @Binding var node: Node

    var body: some View {
        let s = model.settings
        Form {
            Section {
                ForEach(ModKey.allCases, id: \.self) { k in
                    OptionPicker(title: L.t("settings.mods.\(k.rawValue)"), globalLabel: L.t("settings.modTargets.\(s.mod(k).rawValue)"),
                                 options: ModTarget.allCases.map { ($0.rawValue, L.t("settings.modTargets.\($0.rawValue)")) },
                                 value: Binding(get: { node.raw["mods"]?[k.rawValue]?.stringValue },
                                                set: { v in
                                                    var m = node.raw["mods"]?.objectValue ?? [:]
                                                    m[k.rawValue] = v.map { .string($0) }
                                                    node.raw["mods"] = m.isEmpty ? nil : .object(m)
                                                }))
                }
            } footer: {
                Text(L.t("conn.keyboardHint")).font(.caption).foregroundStyle(.secondary)
            }
            OptionPicker(title: L.t("settings.rdpInput"), globalLabel: L.t("settings.rdpInputs.\(s.string("rdpInput"))"),
                         options: RdpInputMode.allCases.map { ($0.rawValue, L.t("settings.rdpInputs.\($0.rawValue)")) },
                         value: Binding(get: { node.option("input") }, set: { node.setOption("input", $0) }))
        }
        .formStyle(.grouped)
    }
}

struct FolderEditor: View {
    @Environment(AppModel.self) private var model
    @State var node: Node

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField(L.t("conn.name"), text: $node.name, prompt: Text(L.t("tree.newFolderName")))
                Section {
                    VpnServicePicker(value: Binding(get: { node.vpn }, set: { node.vpn = $0 }))
                } footer: {
                    Text(L.t("folder.vpnHint")).font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    GfxPicker(node: $node)
                } footer: {
                    Text(L.t("folder.rdpHint")).font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button(L.t("common.cancel")) { model.cancelEditing() }.keyboardShortcut(.cancelAction)
                Button(L.t("common.save")) { model.commitEditing(node) }.keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 460, height: 380)
    }
}
#endif
