#if os(macOS)
import AppKit
import OrkestroCore
import UniformTypeIdentifiers

/// "Connect With" for an RDP connection: the programs macOS knows for .rdp files (the list Finder
/// shows under "Open With"), and a file with the connection's address and port handed to the
/// chosen one. The connection's VPN is brought up first when it is down, and then left alone:
/// the app does not follow the other program (VpnEngine.bringUp).
@MainActor
enum ExternalRdp {
    struct App: Identifiable {
        let url: URL
        let name: String
        let isDefault: Bool
        var id: String { url.path }
    }

    /// The default program first, then the others; never this app itself.
    static func apps() -> [App] {
        guard let type = UTType(filenameExtension: "rdp") else { return [] }
        let ws = NSWorkspace.shared
        let def = ws.urlForApplication(toOpen: type)?.standardizedFileURL
        var urls = ws.urlsForApplications(toOpen: type).map(\.standardizedFileURL)
        if let def {
            urls.removeAll { $0 == def }
            urls.insert(def, at: 0)
        }
        let own = Bundle.main.bundleURL.standardizedFileURL
        var seen = Set<String>()
        return urls.filter { $0 != own && seen.insert($0.path).inserted }.map { App(url: $0, name: name(of: $0), isDefault: $0 == def) }
    }

    /// The program's name as Finder shows it, without ".app".
    static func name(of app: URL) -> String {
        let n = FileManager.default.displayName(atPath: app.path)
        return n.hasSuffix(".app") ? String(n.dropLast(4)) : n
    }

    /// The files written for other programs; cleared at every start.
    static var folder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("Orkestro Open", isDirectory: true) }

    static func clear() { try? FileManager.default.removeItem(at: folder) }

    /// The VPN first (a notice while it comes up; an error instead of the program when it
    /// does not), then the program.
    static func connect(_ node: Node, with app: URL) {
        let model = AppModel.shared
        guard let vpn = Tree.vpn(for: node, in: model.nodes) else {
            open(node, with: app)
            return
        }
        Task { @MainActor in
            let up = await VpnController.shared.isUp(vpn)
            let note = up ? nil : model.toast(L.t("vpn.bringingUp", vpn.vpnShown), sticky: true)
            let r = await VpnController.shared.bringUp(vpn, host: node.host)
            if let note { model.dismiss(toast: note) }
            if let e = r.error {
                model.toast(e, tone: .error)
                return
            }
            open(node, with: app)
        }
    }

    static func open(_ node: Node, with app: URL) {
        do {
            // One folder per file: two connections of one name don't overwrite each other.
            let dir = folder.appendingPathComponent(UUID().uuidString.prefix(8).description, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent(RdpFile.fileName(for: node.name))
            try RdpFile.text(host: node.host, port: node.port).write(to: file, atomically: true, encoding: .utf8)
            NSWorkspace.shared.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                guard let error else { return }
                let text = error.localizedDescription
                DispatchQueue.main.async {
                    // `_ =`: toast gives back its id, and Swift 6.3 (Xcode 26) won't infer the
                    // closure as Void then (the release build on macOS 26 failed on it).
                    MainActor.assumeIsolated { _ = AppModel.shared.toast(text, tone: .error) }
                }
            }
        } catch {
            AppModel.shared.toast(AppModel.shared.message(error), tone: .error)
        }
    }

    /// "Other…": any program, for this once.
    static func chooseAndOpen(_ node: Node) {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.application]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = L.t("tree.openInChoose")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        connect(node, with: url)
    }
}
#endif
