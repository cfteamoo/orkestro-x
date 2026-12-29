#if os(macOS)
import AppKit
import OrkestroCore
import SwiftUI
import UniformTypeIdentifiers

/// Settings window (⌘,): one tab per section, every change saved at once.
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label(L.t("settings.sections.general"), systemImage: "gearshape") }
            ListSettings().tabItem { Label(L.t("settings.sections.appearance"), systemImage: "paintpalette") }
            RdpSettings().tabItem { Label(L.t("settings.sections.rdp"), systemImage: "display") }
            TerminalSettings().tabItem { Label(L.t("settings.sections.terminal"), systemImage: "apple.terminal") }
            FilesSettings().tabItem { Label(L.t("settings.sections.files"), systemImage: "externaldrive.connected.to.line.below") }
            VpnSettings().tabItem { Label(L.t("settings.sections.vpn"), systemImage: "network.badge.shield.half.filled") }
            NotificationSettings().tabItem { Label(L.t("settings.sections.notifications"), systemImage: "bell") }
            SecuritySettings().tabItem { Label(L.t("settings.sections.security"), systemImage: "lock") }
        }
        .frame(width: 620, height: 560)
    }
}

/// Bindings into the settings that save on every change.
@MainActor
struct SettingsBindings {
    let model: AppModel

    func bool(_ key: String) -> Binding<Bool> {
        Binding(get: { model.settings.bool(key) }, set: { v in model.updateSettings { $0.set(key, v) } })
    }

    func string(_ key: String) -> Binding<String> {
        Binding(get: { model.settings.string(key) }, set: { v in model.updateSettings { $0.set(key, v) } })
    }

    func int(_ key: String) -> Binding<Int> {
        Binding(get: { model.settings.int(key) }, set: { v in model.updateSettings { $0.set(key, v) } })
    }

    func double(_ key: String) -> Binding<Double> {
        Binding(get: { Double(model.settings.int(key)) }, set: { v in model.updateSettings { $0.set(key, Int(v.rounded())) } })
    }
}

/// A hint: the system's subheadline (11 pt), grey — the same in Settings and in the properties
/// windows (0.94; Settings had 10 pt, the properties windows 11).
struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.subheadline).fontWeight(.regular).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// An item with its hint under it, in one row of the Form: no line between them, as "Picture
/// scale" and the rows of the properties windows (0.94; a hint of its own was a row of its own,
/// with the Form's line above it).
struct Hinted<Control: View>: View {
    let hint: String
    let control: Control
    init(_ hint: String, @ViewBuilder control: () -> Control) {
        self.hint = hint
        self.control = control()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            control
            Hint(hint)
        }
    }
}

/// A section's header with a hint about the whole section under its title, above the card — as
/// the cards of the properties windows (0.94). No title: only the hint (a tab without titles).
struct SectionTitle: View {
    let title: String?
    let hint: String
    init(_ title: String?, hint: String) {
        self.title = title
        self.hint = hint
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let title { Text(title) }
            Hint(hint).textCase(nil)
        }
    }
}

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @State private var checking = false

    var body: some View {
        let b = SettingsBindings(model: model)
        let updates = Updates.shared
        Form {
            Section {
                Hinted(L.t("settings.languageHint")) {
                    Picker(L.t("settings.language"), selection: b.string("language")) {
                        Text("English").tag("en")
                        Text("Русский").tag("ru")
                    }
                }
                Picker(L.t("settings.theme"), selection: b.string("theme")) {
                    ForEach(["system", "light", "dark"], id: \.self) { Text(L.t("settings.themes.\($0)")).tag($0) }
                }
            }
            Section {
                Toggle(L.t("settings.checkOnLaunch"), isOn: b.bool("checkUpdates"))
                Hinted(L.t("settings.betaUpdatesHint")) {
                    Toggle(L.t("settings.betaUpdates"), isOn: b.bool("betaUpdates"))
                }
                HStack {
                    Button(L.t("settings.checkNow")) { updates.check(silent: false) }
                        .disabled(updates.checking)
                    if updates.checking { ProgressView().controlSize(.small) }
                    Spacer()
                    Text(updates.statusText).foregroundStyle(.secondary).font(.callout)
                }
            } header: {
                SectionTitle(L.t("settings.sections.updates"), hint: L.t("settings.updatesHint"))
            }
            // "Open Documentation" in a connection's menu: off out of the box; the folders show
            // only while it is on. Saved at once, as every setting.
            Section(L.t("settings.sections.docs")) {
                Hinted(L.t("settings.docsHint")) {
                    Toggle(L.t("settings.docsEnabled"), isOn: b.bool("docsEnabled"))
                }
                if model.settings.docsEnabled {
                    ForEach(model.settings.docsFolders, id: \.self) { path in
                        HStack {
                            Text((path as NSString).abbreviatingWithTildeInPath)
                                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                            Spacer()
                            Button(L.t("settings.docsRemove")) { removeDocsFolder(path) }
                        }
                    }
                    HStack {
                        Hint(L.t("settings.docsSubfolders"))
                        Button(L.t("settings.docsAdd")) { addDocsFolders() }
                    }
                    // A row with the value and "Change…", not a field: the only text field of
                    // the Settings window took the cursor every time the window opened (1.1-beta6).
                    Hinted(L.t("settings.docsTypesHint")) {
                        LabeledContent(L.t("settings.docsTypes")) {
                            let types = model.settings.docsTypes
                            Text(types.isEmpty ? L.t("settings.docsTypesAll") : types.joined(separator: ", "))
                                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                            Button(L.t("backup.change")) { changeDocsTypes() }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    /// The types are typed in a small window; saved written the usual way ("txt, md").
    private func changeDocsTypes() {
        let a = NSAlert()
        a.messageText = L.t("settings.docsTypes")
        a.informativeText = L.t("settings.docsTypesHint")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = model.settings.docsTypes.joined(separator: ", ")
        field.placeholderString = L.t("settings.docsTypesAll")
        a.accessoryView = field
        a.addButton(withTitle: L.t("common.save"))
        a.addButton(withTitle: L.t("common.cancel"))
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let text = DocSearch.types(field.stringValue).joined(separator: ", ")
        if model.settings.string("docsTypes") != text { model.updateSettings { $0.set("docsTypes", text) } }
    }

    private func removeDocsFolder(_ path: String) {
        model.updateSettings { s in s.docsFolders = s.docsFolders.filter { $0 != path } }
    }

    private func addDocsFolders() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = true
        p.prompt = L.t("docs.choosePrompt")
        guard p.runModal() == .OK else { return }
        let added = p.urls.map { $0.standardizedFileURL.path }
        model.updateSettings { s in s.docsFolders = s.docsFolders + added }
    }
}

struct ListSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let b = SettingsBindings(model: model)
        let s = model.settings
        Form {
            Section(L.t("settings.order")) {
                Picker(L.t("settings.order"), selection: b.string("sort")) {
                    Text(L.t("settings.sortAz")).tag("az")
                    Text(L.t("settings.sortManual")).tag("manual")
                }
                // Against a slip of the mouse: rows of the tree can't be dragged while this is on.
                if let until = model.dragAllowedUntil {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(L.t("settings.dragLock"), isOn: b.bool("treeDragLock"))
                        HStack(spacing: 10) {
                            Text(L.t("dragLock.allowedUntil", until.formatted(date: .omitted, time: .shortened)))
                                .font(.system(size: 11)).foregroundStyle(.orange)
                            Button(L.t("dragLock.lockNow")) { model.lockDraggingNow() }.controlSize(.small)
                        }
                    }
                } else {
                    Hinted(L.t("settings.dragLockHint")) {
                        Toggle(L.t("settings.dragLock"), isOn: b.bool("treeDragLock"))
                    }
                }
            }
            Section(L.t("settings.icons")) {
                Hinted(L.t("settings.iconOpensHint")) {
                    Toggle(L.t("settings.iconOpens"), isOn: b.bool("iconOpensProperties"))
                }
                Picker(L.t("settings.iconColorMode"), selection: b.string("iconColorMode")) {
                    Text(L.t("settings.iconModes.single")).tag("single")
                    Text(L.t("settings.iconModes.type")).tag("type")
                }
                if s.string("iconColorMode") == "type" {
                    ForEach(NodeKind.allCases, id: \.self) { k in
                        ColorRow(title: L.t("settings.typeNames.\(k.rawValue)"),
                                 index: Binding(get: { model.settings.typeColor(k) },
                                                set: { v in model.updateSettings { $0.setNested("typeColors", k.rawValue, .number(Double(v))) } }),
                                 custom: Binding(get: { model.settings.typeCustomColor(k) },
                                                 set: { v in model.updateSettings { $0.setNested("typeCustomColors", k.rawValue, .string(v)) } }))
                    }
                } else {
                    ColorRow(title: L.t("settings.color"), index: b.int("iconColor"), custom: b.string("iconCustomColor"))
                }
                Picker(L.t("settings.weight"), selection: b.string("iconWeight")) {
                    Text(L.t("settings.regular")).tag("regular")
                    Text(L.t("settings.weights.semibold")).tag("bold")
                    Text(L.t("settings.high")).tag("heavy")
                }
                Picker(L.t("settings.iconSize"), selection: b.int("listIconSize")) {
                    ForEach([16, 18, 20], id: \.self) { Text("\($0) px").tag($0) }
                }
            }
            Section(L.t("settings.text")) {
                Picker(L.t("settings.textSize"), selection: b.int("listFontSize")) {
                    ForEach(11...15, id: \.self) { Text("\($0) px").tag($0) }
                }
                Picker(L.t("settings.fontWeight"), selection: b.string("listFontWeight")) {
                    ForEach(["regular", "medium", "semibold"], id: \.self) { Text(L.t("settings.weights.\($0)")).tag($0) }
                }
                Picker(L.t("settings.rowHeight"), selection: b.int("listRowHeight")) {
                    ForEach([22, 24, 28], id: \.self) { Text("\($0) px").tag($0) }
                }
                Picker(L.t("settings.contrast"), selection: b.string("contrast")) {
                    Text(L.t("settings.high")).tag("high")
                    Text(L.t("settings.normal")).tag("normal")
                }
            }
            // The buttons are in the system toolbar, always compact and without labels.
            Section {
                // First (the owner's wish, 0.77). Only the row's height changes: the toolbar row of
                // macOS (40 pt) or a plain title bar's (compact).
                Picker(L.t("settings.tabSize"), selection: b.string("tabSize")) {
                    ForEach(["normal", "compact"], id: \.self) { m in
                        Text(L.t("settings.tabSizes.\(m)")).tag(m)
                    }
                }
                // Flat, square or rounded (0.80): the same in both sizes.
                Picker(L.t("settings.tabStyle"), selection: Binding(
                    get: { TabColors.style(in: s) },
                    set: { v in model.updateSettings { $0.set("tabStyle", v) } })) {
                    ForEach(TabColors.styles, id: \.self) { m in
                        Text(L.t("settings.tabStyles.\(m)")).tag(m)
                    }
                }
                // Light theme only: the strip, the same for every style (0.85); the active tab is
                // white (0.89: no Custom set, no Outline item).
                // The sets are listed from the lightest to the darkest (the owner's wish, 0.93).
                Hinted(L.t("settings.colorOrderHint")) {
                    Picker(L.t("settings.tabColors"), selection: Binding(
                        get: { TabColors.setName(in: s) },
                        set: { v in model.updateSettings { $0.set("tabColors", v) } })) {
                        ForEach(TabColors.sets, id: \.self) { m in
                            Text(L.t("settings.tabColorSets.\(m)")).tag(m)
                        }
                    }
                }
                Picker(L.t("settings.tabCompany"), selection: b.string("tabCompanyMode")) {
                    ForEach(["always", "same", "never"], id: \.self) { m in
                        Text(L.t("settings.tabCompanyModes.\(m)")).tag(m)
                    }
                }
                Picker(L.t("settings.tabCompanyWidth"), selection: b.string("tabCompanyWidth")) {
                    ForEach(["short", "medium", "long", "full"], id: \.self) { w in
                        Text(L.t("settings.tabCompanyWidths.\(w)")).tag(w)
                    }
                }
                .disabled(s.string("tabCompanyMode") == "never")
                // Inside the card, under its item, as the other hints (the owner's wish, 0.89).
                Hinted(L.t("settings.tabCompanyHint")) {
                    Toggle(L.t("settings.tabCompanyPlain"), isOn: b.bool("tabCompanyPlain"))
                        .disabled(s.string("tabCompanyMode") == "never")
                }
            } header: {
                Text(L.t("settings.sections.tabs"))
            }
            // Background (the owner's wish, 0.81): Home, the connecting screen, "Session ended" and
            // the screen without tabs. Light theme only. Before the toolbar, the last section.
            Section {
                Hinted(L.t("settings.colorOrderHint")) {
                    Picker(L.t("settings.backgroundColor"), selection: Binding(
                        get: { TabColors.pageSetName(in: s) },
                        set: { v in model.updateSettings { $0.set("pageColors", v) } })) {
                        ForEach(TabColors.pageSets, id: \.self) { m in
                            Text(L.t("settings.tabColorSets.\(m)")).tag(m)
                        }
                    }
                }
            } header: {
                Text(L.t("settings.sections.background"))
            }
            // One row per button, as in Orkestro: icon and name, order arrows and a switch.
            Section {
                ToolbarEditor(hint: L.t("settings.toolbarHint"))
            } header: {
                Text(L.t("settings.sections.toolbar"))
            }
        }
        .formStyle(.grouped)
    }
}

/// Colour swatches as in Orkestro: round, 18 pt — the system colour (a rainbow), the palette and
/// your own colour (dashed with + until chosen, then inside a dashed ring; a click opens the macOS
/// Colors window). The
/// chosen one has a grey ring with a small gap.
struct ColorRow: View {
    let title: String
    @Binding var index: Int
    @Binding var custom: String
    @State private var panel = ColorPanelLink()

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 7) {
                swatch(selected: index == -1) {
                    Circle().fill(AngularGradient(colors: [.red, .orange, .yellow, .green, .blue, .purple, .red], center: .center))
                }
                .onTapGesture { index = -1 }
                .help(L.t("settings.systemColor"))
                ForEach(Palette.colors.indices, id: \.self) { i in
                    swatch(selected: index == i) { Circle().fill(Palette.color(i, custom: "")) }
                        .onTapGesture { index = i }
                }
                swatch(selected: index == -2) {
                    if let c = Color(hex: custom), !custom.isEmpty {
                        // Your own colour inside a dashed ring: it can be changed (0.89).
                        Circle().strokeBorder(Color.secondary, style: StrokeStyle(lineWidth: 1.5, dash: [2.5, 2]))
                            .overlay(Circle().fill(c).padding(3.5))
                    } else {
                        Circle().strokeBorder(Color.secondary, style: StrokeStyle(lineWidth: 1.5, dash: [2.5, 2]))
                            .overlay(Image(systemName: "plus").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary))
                    }
                }
                .onTapGesture {
                    if !custom.isEmpty { index = -2 }
                    panel.open(start: Color(hex: custom) ?? .blue) { hex in
                        custom = hex
                        index = -2
                    }
                }
                .help(L.t("settings.customColor"))
            }
        }
    }

    private func swatch<S: View>(selected: Bool, @ViewBuilder _ fill: () -> S) -> some View {
        fill()
            .frame(width: 18, height: 18)
            .padding(2)
            .overlay(Circle().stroke(Color.gray.opacity(selected ? 0.6 : 0), lineWidth: 2))
            .contentShape(Circle())
    }
}

/// The macOS Colors window for one swatch: its changes arrive while you drag, so they are
/// written once they settle (250 ms).
@MainActor
final class ColorPanelLink: NSObject {
    private var onPick: ((String) -> Void)?
    private var pending: DispatchWorkItem?

    func open(start: Color, onPick: @escaping (String) -> Void) {
        self.onPick = onPick
        let p = NSColorPanel.shared
        p.showsAlpha = false
        // The panel is shared by every colour row. Its previous row stops listening first:
        // the start colour set below must not reach it (0.83 — the Background colour, for one,
        // could end up as the icons' own colour, a near-white swatch with no dashed ring).
        p.setTarget(nil)
        p.setAction(nil)
        p.color = NSColor(start)
        p.setTarget(self)
        p.setAction(#selector(changed(_:)))
        p.orderFront(nil)
    }

    @objc private func changed(_ sender: NSColorPanel) {
        let hex = Color(nsColor: sender.color).hexString
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.onPick?(hex) }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
    }
}

/// Which toolbar buttons are shown, in order (checkbox + up/down).
struct ToolbarEditor: View {
    @Environment(AppModel.self) private var model
    /// Under "Add Button" (the owner's choice, 0.89), in its row; under the last button when
    /// every button is on and there is nothing to add.
    let hint: String

    var body: some View {
        let shown = model.settings.toolbar
        let hidden = Settings.allToolbarButtons.filter { !shown.contains($0) }
        // Rows of the Form's section, each a toggle with its label, as in RDP and VPN: macOS sizes
        // the row and the switch (a bare switch beside the label came out full size, the rows taller).
        // Only the buttons that are on (the owner's choice: the full list took too much room); the
        // rest are added from the menu in the last row, and a button switched off goes back there.
        ForEach(shown, id: \.self) { b in
            if hidden.isEmpty && b == shown.last {
                Hinted(hint) { row(b, shown: shown) }
            } else {
                row(b, shown: shown)
            }
        }
        if !hidden.isEmpty {
            Hinted(hint) {
                HStack {
                    Menu {
                        ForEach(hidden, id: \.self) { b in
                            Button {
                                model.updateSettings { s in s.toolbar = s.toolbar + [b] }
                            } label: {
                                Label(L.t("toolbar.\(b)"), systemImage: SidebarToolbar.icon(b))
                            }
                        }
                    } label: {
                        Label(L.t("settings.addButton"), systemImage: "plus")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    Spacer()
                }
            }
        }
    }

    /// One button that is on: a toggle with its icon and name, and the order arrows.
    private func row(_ b: String, shown: [String]) -> some View {
        let on = true
        return Toggle(isOn: Binding(get: { on }, set: { v in
            model.updateSettings { s in
                var t = s.toolbar
                if v { t.append(b) } else { t.removeAll { $0 == b } }
                s.toolbar = t
            }
        })) {
            HStack(spacing: 10) {
                SidebarToolbar.image(b, size: 15)
                    .frame(width: 22)
                    .foregroundStyle(on ? Color.primary : Color.secondary)
                Text(L.t("toolbar.\(b)"))
                    .foregroundStyle(on ? Color.primary : Color.secondary)
                Spacer()
                if let i = shown.firstIndex(of: b) {
                    Button { move(i, -1) } label: { Image(systemName: "chevron.up") }
                        .disabled(i == 0)
                        .help(L.t("settings.moveUp"))
                    Button { move(i, 1) } label: { Image(systemName: "chevron.down") }
                        .disabled(i == shown.count - 1)
                        .help(L.t("settings.moveDown"))
                }
            }
            .buttonStyle(.borderless)
        }
    }

    private func move(_ i: Int, _ d: Int) {
        model.updateSettings { s in
            var t = s.toolbar
            let j = i + d
            guard t.indices.contains(j) else { return }
            t.swapAt(i, j)
            s.toolbar = t
        }
    }
}

struct TerminalSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let b = SettingsBindings(model: model)
        Form {
            Hinted(L.t("settings.terminalHint")) {
                Picker(L.t("settings.terminal"), selection: b.string("terminalTheme")) {
                    ForEach(TermTheme.allCases, id: \.self) { Text(L.t("settings.termThemes.\($0.rawValue)")).tag($0.rawValue) }
                }
            }
            Hinted(L.t("settings.fontSizeHint")) {
                Stepper(value: b.int("sshFontSize"), in: 9...28) {
                    LabeledContent(L.t("settings.fontSize"), value: "\(model.settings.int("sshFontSize")) px")
                }
            }
            Picker(L.t("settings.scrollback"), selection: b.int("sshScrollback")) {
                ForEach([1000, 5000, 10000, 50000, 100000], id: \.self) { Text(L.t("settings.scrollbackLines", $0)).tag($0) }
            }
            Hinted(L.t("settings.optionMetaHint")) {
                Toggle(L.t("settings.optionMeta"), isOn: b.bool("sshOptionMeta"))
            }
            Hinted(L.t("settings.hostKeyCheckHint")) {
                Toggle(L.t("settings.hostKeyCheck"), isOn: b.bool("sshHostKeyCheck"))
            }
        }
        .formStyle(.grouped)
    }
}

struct RdpSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let b = SettingsBindings(model: model)
        let s = model.settings
        Form {
            Section(L.t("settings.display")) {
                Hinted(L.t("settings.retinaHint")) {
                    Toggle(L.t("settings.highDpi"), isOn: b.bool("rdpHighDpi"))
                }
                VStack(alignment: .leading) {
                    LabeledContent(L.t("settings.zoom"), value: "\(s.int("rdpZoom"))%")
                    // Symmetric scale: 50 % at the left, 100 % in the middle, 200 % at the right
                    // (each half doubles), rounded to 5 % — as in Orkestro.
                    Slider(value: Binding(get: { log2(Double(s.int("rdpZoom")) / 50) / 2 },
                                          set: { p in b.int("rdpZoom").wrappedValue = min(200, max(50, Int((50 * pow(2, p * 2) / 5).rounded()) * 5)) }),
                           in: 0...1)
                    HStack {
                        Text(L.t("settings.zoomSmaller"))
                        Spacer()
                        Text("100%")
                        Spacer()
                        Text(L.t("settings.zoomLarger"))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Hint(L.t("settings.zoomHint"))
                }
                Picker(L.t("settings.resolution"), selection: b.string("rdpResolution")) {
                    ForEach(RdpResolution.allCases, id: \.self) { Text(resolutionLabel($0.rawValue)).tag($0.rawValue) }
                }
                Picker(L.t("settings.colorDepth"), selection: b.int("rdpColorDepth")) {
                    ForEach(rdpColorDepths, id: \.self) { Text(L.t("settings.depth", $0)).tag($0) }
                }
            }
            Section(L.t("settings.graphics")) {
                Hinted(L.t("settings.graphicsHint")) {
                    Picker(L.t("settings.graphicsMode"), selection: b.string("rdpGfx")) {
                        ForEach(GfxMode.allCases, id: \.self) { Text(L.t("settings.gfx.\($0.rawValue)")).tag($0.rawValue) }
                    }
                }
                Hinted(L.t("settings.rdpRendererHint")) {
                    Picker(L.t("settings.rdpRenderer"), selection: b.string("rdpRenderer")) {
                        Text(L.t("settings.rdpRenderers.metal")).tag("metal")
                        Text(L.t("settings.rdpRenderers.cg")).tag("cg")
                    }
                }
            }
            Section(L.t("settings.performance")) {
                ForEach(PerfKey.allCases, id: \.self) { k in
                    Toggle(L.t("settings.perf.\(k.rawValue)"), isOn: Binding(
                        get: { model.settings.perf(k) },
                        set: { v in model.updateSettings { $0.setNested("rdpPerf", k.rawValue, .bool(v)) } }))
                }
            }
            Section(L.t("settings.modifiers")) {
                // The hint is about all the keys: under the last of them, in its row.
                ForEach(ModKey.allCases, id: \.self) { k in
                    if k == ModKey.allCases.last {
                        Hinted(L.t("settings.modifiersHint")) { modPicker(k) }
                    } else {
                        modPicker(k)
                    }
                }
                Hinted(L.t("settings.rdpInputHint")) {
                    Picker(L.t("settings.rdpInput"), selection: b.string("rdpInput")) {
                        ForEach(RdpInputMode.allCases, id: \.self) { Text(L.t("settings.rdpInputs.\($0.rawValue)")).tag($0.rawValue) }
                    }
                }
                Hinted(L.t("settings.scrollingHint")) {
                    Picker(L.t("settings.scrolling"), selection: b.string("scrollSpeed")) {
                        ForEach(ScrollSpeed.allCases, id: \.self) { Text(L.t("settings.speeds.\($0.rawValue)")).tag($0.rawValue) }
                    }
                }
            }
            Section(L.t("settings.clipSound")) {
                Toggle(L.t("settings.clipboard"), isOn: b.bool("rdpClipboard"))
                Picker(L.t("settings.sound"), selection: b.string("rdpSound")) {
                    ForEach(RdpSound.allCases, id: \.self) { Text(L.t("settings.sounds.\($0.rawValue)")).tag($0.rawValue) }
                }
                Hinted(L.t("settings.nlaHint")) {
                    Toggle(L.t("settings.nla"), isOn: b.bool("rdpNla"))
                }
                Hinted(L.t("settings.certCheckHint")) {
                    Toggle(L.t("settings.certCheck"), isOn: b.bool("rdpCertCheck"))
                }
            }
        }
        .formStyle(.grouped)
    }

    /// What one Mac key sends to the server.
    private func modPicker(_ k: ModKey) -> some View {
        Picker(L.t("settings.mods.\(k.rawValue)"), selection: Binding(
            get: { model.settings.mod(k).rawValue },
            set: { v in model.updateSettings { $0.setNested("rdpMods", k.rawValue, .string(v)) } })) {
            ForEach(ModTarget.allCases, id: \.self) { Text(L.t("settings.modTargets.\($0.rawValue)")).tag($0.rawValue) }
        }
    }
}

struct FilesSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let b = SettingsBindings(model: model)
        let s = model.settings
        Form {
            Section {
                Picker(L.t("settings.files.downloadTo"), selection: b.string("filesDownloadMode")) {
                    ForEach(["downloads", "ask", "custom"], id: \.self) { Text(L.t("settings.files.downloadModes.\($0)")).tag($0) }
                }
                if s.string("filesDownloadMode") == "custom" {
                    HStack {
                        Text(s.string("filesDownloadDir").isEmpty ? "—" : s.string("filesDownloadDir"))
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Spacer()
                        Button(L.t("settings.files.choose")) {
                            let p = NSOpenPanel()
                            p.canChooseDirectories = true
                            p.canChooseFiles = false
                            if p.runModal() == .OK, let u = p.url { model.updateSettings { $0.set("filesDownloadDir", u.path) } }
                        }
                    }
                }
            } header: {
                // About the whole tab: at its top, above the first section's title (0.94).
                VStack(alignment: .leading, spacing: 12) {
                    Hint(L.t("settings.files.hint")).textCase(nil)
                    Text(L.t("settings.files.downloads"))
                }
            }
            Section(L.t("settings.files.uploads")) {
                Hinted(L.t("settings.files.conflictHint")) {
                    Picker(L.t("settings.files.conflict"), selection: b.string("filesConflict")) {
                        ForEach(["replace", "ask", "skip"], id: \.self) { Text(L.t("settings.files.conflicts.\($0)")).tag($0) }
                    }
                }
                Picker(L.t("settings.files.parallel"), selection: b.int("filesParallel")) {
                    ForEach(1...4, id: \.self) { Text("\($0)").tag($0) }
                }
            }
            Section(L.t("settings.files.opening")) {
                Picker(L.t("settings.files.doubleClick"), selection: b.string("filesDoubleClick")) {
                    ForEach(["auto", "edit", "download"], id: \.self) { Text(L.t("settings.files.doubleClicks.\($0)")).tag($0) }
                }
                HStack {
                    Text(L.t("settings.files.editor"))
                    Spacer()
                    Text(s.string("filesEditor").isEmpty ? L.t("settings.files.editorSystem")
                         : URL(fileURLWithPath: s.string("filesEditor")).deletingPathExtension().lastPathComponent)
                        .foregroundStyle(.secondary)
                    Button(L.t("settings.files.editorPick")) {
                        let p = NSOpenPanel()
                        p.allowedContentTypes = [.application]
                        p.directoryURL = URL(fileURLWithPath: "/Applications")
                        if p.runModal() == .OK, let u = p.url { model.updateSettings { $0.set("filesEditor", u.path) } }
                    }
                    if !s.string("filesEditor").isEmpty {
                        Button { model.updateSettings { $0.set("filesEditor", "") } } label: { Image(systemName: "xmark.circle") }
                            .buttonStyle(.borderless)
                    }
                }
            }
            Section(L.t("settings.files.list")) {
                Toggle(L.t("settings.files.showHidden"), isOn: b.bool("filesShowHidden"))
            }
            Section(L.t("settings.files.newConnections")) {
                Picker(L.t("settings.files.protocol"), selection: b.string("ftpDefaultProtocol")) {
                    ForEach(FtpEncryption.allCases, id: \.self) { Text(L.t("conn.encryptions.\($0.rawValue)")).tag($0.rawValue) }
                }
                Hinted(L.t("settings.ftpsCertCheckHint")) {
                    Toggle(L.t("settings.certCheck"), isOn: b.bool("ftpsCertCheck"))
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct VpnSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let b = SettingsBindings(model: model)
        Form {
            Section {
                Toggle(L.t("settings.vpnAfterLast"), isOn: b.bool("vpnDisconnectAfterLast"))
                Toggle(L.t("settings.vpnOnQuit"), isOn: b.bool("vpnDisconnectOnQuit"))
                Toggle(L.t("settings.vpnShowInTabBar"), isOn: b.bool("vpnShowInTabBar"))
                Hinted(L.t("settings.vpnSwitchOthersHint")) {
                    Toggle(L.t("settings.vpnSwitchOthers"), isOn: b.bool("vpnSwitchOthers"))
                }
                Toggle(L.t("settings.vpnAskSwitch"), isOn: b.bool("vpnAskSwitch"))
                    .disabled(!model.settings.bool("vpnSwitchOthers"))
            } header: {
                // About the whole tab, above its card (0.94).
                SectionTitle(nil, hint: L.t("settings.vpnHint"))
            }
        }
        .formStyle(.grouped)
    }
}

/// Cards, the "download finished" notice, the Dock bar and how much RDP downloads at once.
struct NotificationSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let b = SettingsBindings(model: model)
        Form {
            Section {
                Hinted(L.t("notify.rdpCardsHint")) {
                    Picker(L.t("notify.rdpCards"), selection: b.string("notifyRdpCards")) { sizes }
                }
                Hinted(L.t("notify.autoDownloadHint")) {
                    Picker(L.t("notify.autoDownload"), selection: b.int("rdpAutoDownloadMb")) {
                        ForEach([1, 10, 50, 100], id: \.self) { mb in
                            Text(L.t("notify.upTo", L.bytes(Int64(mb) * 1024 * 1024))).tag(mb)
                        }
                        Text(L.t("notify.alwaysAsk")).tag(0)
                    }
                }
            }
            Section {
                Hinted(L.t("notify.fileCardsHint")) {
                    Picker(L.t("notify.fileCards"), selection: b.string("notifyFileCards")) { sizes }
                }
            }
            Section {
                Hinted(L.t("notify.doneHint")) {
                    Toggle(L.t("notify.done"), isOn: b.bool("notifyDone"))
                }
                Toggle(L.t("notify.dock"), isOn: b.bool("notifyDock"))
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var sizes: some View {
        Text(L.t("notify.size.any")).tag("any")
        Text(L.t("notify.size.mb")).tag("mb")
        Text(L.t("notify.size.off")).tag("off")
    }
}

struct SecuritySettings: View {
    @Environment(AppModel.self) private var model
    @State private var newPassword = ""
    @State private var repeatPassword = ""
    @State private var error: String?
    @State private var backups: [BackupInfo] = []
    /// Changing the master password: the three fields are shown (as in Orkestro Classic).
    @State private var changing = false
    @State private var currentPassword = ""
    /// "Set My Password…" was pressed: the two fields are shown.
    @State private var setting = false

    var body: some View {
        let b = SettingsBindings(model: model)
        Form {
            Section {
                if model.store.hasOwnPassword {
                    Text(L.t("settings.masterOn"))
                    // Only with a password of the user's own: the default one is no secret, the
                    // app opens with it without asking.
                    Hinted(L.t("settings.rememberHint")) {
                        Toggle(L.t("settings.rememberMaster"), isOn: Binding(
                            get: { model.settings.rememberMaster },
                            set: { on in
                                do {
                                    try model.store.setRemember(on)
                                    model.settings = model.store.settings
                                } catch { model.toast(model.message(error), tone: .error) }
                            }))
                    }
                    // There is no way back to a default password: one's own is only changed.
                    Button(L.t("settings.changePasswordMore")) {
                        changing.toggle()
                        currentPassword = ""
                        newPassword = ""
                        repeatPassword = ""
                        error = nil
                    }
                    if changing {
                        SecureField(L.t("settings.currentPassword"), text: $currentPassword)
                        SecureField(L.t("settings.newPassword"), text: $newPassword)
                        SecureField(L.t("settings.again"), text: $repeatPassword)
                        if let error { Text(error).foregroundStyle(.red).font(.callout) }
                        Button(L.t("settings.changePassword")) { change() }
                            .disabled(currentPassword.isEmpty || newPassword.isEmpty)
                    }
                } else {
                    // The default password itself is never shown: it is in its file among the backups.
                    Text(L.t("settings.masterOff"))
                    Button(L.t("settings.turnOnMore")) {
                        setting.toggle()
                        newPassword = ""
                        repeatPassword = ""
                        error = nil
                    }
                    if setting {
                        SecureField(L.t("settings.password"), text: $newPassword)
                        SecureField(L.t("settings.again"), text: $repeatPassword)
                        if let error { Text(error).foregroundStyle(.red).font(.callout) }
                        Button(L.t("settings.turnOn")) { turnOn() }
                            .disabled(newPassword.isEmpty)
                    }
                }
            } header: {
                SectionTitle(L.t(model.store.hasOwnPassword ? "settings.masterTitleOwn" : "settings.masterTitleDefault"),
                             hint: L.t("settings.masterHint"))
            }
            Section(L.t("settings.vaultFile")) {
                LabeledContent(L.t("settings.location")) {
                    Text(model.store.paths.vault.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                Button(L.t("settings.showInFinder")) { NSWorkspace.shared.activateFileViewerSelecting([model.store.paths.vault]) }
            }
            Section {
                Toggle(L.t("backup.enabled"), isOn: b.bool("backupEnabled"))
                Picker(L.t("backup.frequency"), selection: b.string("backupFrequency")) {
                    ForEach(["daily", "weekly", "launch"], id: \.self) { Text(L.t("backup.frequencies.\($0)")).tag($0) }
                }
                Picker(L.t("backup.keep"), selection: b.int("backupKeep")) {
                    ForEach([3, 7, 14, 30], id: \.self) { Text(L.t("backup.keepN", $0)).tag($0) }
                }
                LabeledContent(L.t("backup.folder")) {
                    Text((model.store.chosenBackupDir ?? model.store.paths.backupDir).path)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                if model.store.chosenBackupDirMissing {
                    Text(L.t("backup.folderMissing")).font(.callout).foregroundStyle(.orange)
                }
                HStack {
                    Button(L.t("backup.change")) { chooseFolder() }
                    Button(L.t("settings.showInFinder")) { NSWorkspace.shared.open(model.store.backupDir) }
                }
                HStack {
                    Button(L.t("backup.now")) {
                        do {
                            try model.store.backup(label: "manual", keep: model.settings.int("backupKeep"))
                            model.toast(L.t("backup.made"))
                        } catch { model.toast(model.message(error), tone: .error) }
                        reload()
                    }
                }
            } header: {
                SectionTitle(L.t("backup.title"), hint: L.t("backup.hint"))
            }
            Section(L.t("backup.list")) {
                // First: a backup from anywhere — another folder, another computer (1.1, as the
                // Windows app).
                HStack {
                    VStack(alignment: .leading) {
                        Text(L.t("backup.fromElsewhere"))
                        Text(L.t("backup.fromElsewhereHint")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L.t("backup.restoreFromFile")) { restoreFromFile() }
                }
                if backups.isEmpty { Text(L.t("backup.empty")).foregroundStyle(.secondary) }
                ForEach(backups, id: \.name) { bk in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(bk.time.formatted(date: .abbreviated, time: .shortened))
                            Text(kindText(bk)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(L.bytes(bk.size)).foregroundStyle(.secondary).font(.caption)
                        // A backup that can't be opened here says why, and can't be restored
                        // (one with another password can: the password is asked for).
                        Button(L.t("backup.restore")) { restore(bk) }
                            .disabled(bk.access == .otherKey || bk.access == .damaged)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: reload)
    }

    /// The chosen folder may be back (a disk plugged in): the backups made meanwhile move into it.
    private func reload() {
        model.store.gatherBackups()
        backups = model.store.listBackups(checkAccess: true)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = model.store.backupDir
        panel.prompt = L.t("backup.choose")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // Backups of somebody else in the folder: "keep the last N" counts them with one's own
        // and will throw the oldest away. Said once, here; nothing else is done about it. Not
        // for the standard folder (only one's own backups are there) nor the folder in use.
        let standard = url.standardizedFileURL.path == model.store.paths.backupDir.standardizedFileURL.path
        let same = url.standardizedFileURL.path == model.store.backupDir.standardizedFileURL.path
        if !standard, !same, model.store.hasBackups(in: url) {
            let a = NSAlert()
            a.alertStyle = .warning
            a.messageText = L.t("backup.folderHasBackups")
            a.informativeText = L.t("backup.folderHasBackupsText", model.settings.int("backupKeep"))
            a.addButton(withTitle: L.t("backup.chooseThis"))
            a.addButton(withTitle: L.t("common.cancel"))
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        do {
            try model.store.setBackupFolder(url)
            model.settings = model.store.settings
        } catch { model.toast(model.message(error), tone: .error) }
        reload()
    }

    /// "Automatic", and for a backup that needs a word about opening it: "Automatic · another
    /// encryption key — cannot be opened on this Mac" (as in Orkestro).
    private func kindText(_ b: BackupInfo) -> String {
        let kind = b.kind == .update ? L.t("backup.beforeVersion", b.version ?? "") : L.t("backup.kinds.\(b.kind.rawValue)")
        switch b.access {
        case .key: return kind
        case .master: return kind + " · " + L.t("backup.withMaster")
        case .otherKey: return kind + " · " + L.t("backup.otherKey")
        case .damaged: return kind + " · " + L.t("backup.damaged")
        }
    }

    /// With backups on, a new one is made right after the key changes (how many are kept).
    private var backupKeepNow: Int? {
        model.settings.bool("backupEnabled") ? model.settings.int("backupKeep") : nil
    }

    private func turnOn() {
        guard newPassword == repeatPassword else { error = L.t("settings.mismatch"); return }
        guard newPassword.count >= VaultStore.minMasterPassword else {
            error = L.t("settings.tooShort", VaultStore.minMasterPassword)
            return
        }
        do {
            let done = try model.store.enableMasterPassword(newPassword, backupKeep: backupKeepNow)
            model.passwordChanged()
            newPassword = ""
            repeatPassword = ""
            error = nil
            setting = false
            reload()
            ownPasswordSet(done)
        } catch { self.error = model.message(error) }
    }

    /// "Your password is set", once: the default password the file had still opens backups
    /// copied elsewhere earlier, and this is the last place to take it from. It is copied, not
    /// shown.
    private func ownPasswordSet(_ done: VaultStore.OwnPasswordResult) {
        let a = NSAlert()
        a.messageText = L.t("settings.ownSet")
        a.informativeText = (done.skipped == 0 ? L.t("settings.ownSetText") : L.t("settings.ownSetSkipped", done.skipped))
            + "\n\n" + L.t("settings.ownSetEarlier")
        a.addButton(withTitle: L.t("common.done"))
        if done.previous != nil { a.addButton(withTitle: L.t("settings.copyEarlier")) }
        if a.runModal() == .alertSecondButtonReturn, let previous = done.previous {
            let board = NSPasteboard.general
            board.clearContents()
            board.setString(previous, forType: .string)
            model.toast(L.t("settings.earlierCopied"))
        }
    }

    /// The current password is checked; the file and the backups get the new one.
    private func change() {
        guard newPassword == repeatPassword else { error = L.t("settings.mismatch"); return }
        guard newPassword.count >= VaultStore.minMasterPassword else {
            error = L.t("settings.tooShort", VaultStore.minMasterPassword)
            return
        }
        do {
            try model.store.changeMasterPassword(current: currentPassword, to: newPassword, backupKeep: backupKeepNow)
            model.passwordChanged()
            currentPassword = ""
            newPassword = ""
            repeatPassword = ""
            error = nil
            changing = false
            model.toast(L.t("settings.masterChanged"))
            reload()
        } catch { self.error = model.message(error) }
    }

    private func restore(_ b: BackupInfo) {
        let a = NSAlert()
        a.messageText = L.t("backup.restoreConfirm", b.time.formatted(date: .abbreviated, time: .shortened))
        a.addButton(withTitle: L.t("backup.restore"))
        a.addButton(withTitle: L.t("common.cancel"))
        guard a.runModal() == .alertFirstButtonReturn else { return }
        restoring { try model.store.restoreBackup(b.name, password: $0) }
    }

    /// A .orkestro file from another folder or computer: chosen, confirmed, then restored as a
    /// backup is (its password may lie beside it; the file is only read).
    private func restoreFromFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let t = UTType(filenameExtension: "orkestro") { panel.allowedContentTypes = [t] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let a = NSAlert()
        a.messageText = L.t("backup.restoreFileConfirm", url.lastPathComponent)
        a.addButton(withTitle: L.t("backup.restore"))
        a.addButton(withTitle: L.t("common.cancel"))
        guard a.runModal() == .alertFirstButtonReturn else { return }
        restoring { try model.store.restoreFile(url, password: $0) }
    }

    /// One restore, asking for the backup's password while the app doesn't know it.
    private func restoring(_ attempt: (String?) throws -> VaultStatus) {
        var password: String?
        while true {
            do {
                let status = try attempt(password)
                model.settings = model.store.settings
                if status == .locked {
                    model.phase = .locked
                } else {
                    model.nodes = model.store.nodes
                }
                model.toast(L.t("backup.restored"))
                break
            } catch let e as VaultError where e == .backupNeedsPassword || (e == .wrongPassword && password != nil) {
                // A backup locked by a password the app does not know: it is asked for, and the
                // backup comes back re-encrypted with the file's own password.
                guard let typed = askBackupPassword(wrong: e == .wrongPassword) else { break }
                password = typed
            } catch {
                // Nothing was changed; the reason is said (a backup made with another key, a damaged file).
                let why = NSAlert()
                why.alertStyle = .warning
                why.messageText = L.t("backup.restoreFailed")
                why.informativeText = model.message(error)
                why.addButton(withTitle: L.t("common.ok"))
                why.runModal()
                break
            }
        }
        reload()
    }

    private func askBackupPassword(wrong: Bool) -> String? {
        let a = NSAlert()
        a.messageText = L.t("backup.restoreTitle")
        a.informativeText = (wrong ? L.t("vault.wrongMaster") + "\n\n" : "") + L.t("backup.restorePassword")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        a.accessoryView = field
        a.addButton(withTitle: L.t("backup.restore"))
        a.addButton(withTitle: L.t("common.cancel"))
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn, !field.stringValue.isEmpty else { return nil }
        return field.stringValue
    }
}
#endif
