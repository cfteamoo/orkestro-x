#if os(macOS)
import AppKit
import OrkestroCore
import UniformTypeIdentifiers

/// "Connect With" for an RDP connection: the programs macOS knows for .rdp files (the list Finder
/// shows under "Open With"), and a file with the connection's address and port handed to the
/// chosen one. The VPN is not touched: the user brings it up.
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
    static var folder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("Orkestro X Open", isDirectory: true) }

    static func clear() { try? FileManager.default.removeItem(at: folder) }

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
                    MainActor.assumeIsolated { AppModel.shared.toast(text, tone: .error) }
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
        open(node, with: url)
    }
}
#endif
