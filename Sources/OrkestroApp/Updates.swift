#if os(macOS)
import AppKit
import Observation
import OrkestroCore

/// Update check against GitHub Releases of cfteamoo/orkestro-x (pre-releases included while the
/// version is 0.x). Opens the .dmg link; installing stays with the user.
@MainActor
@Observable
final class Updates {
    static let shared = Updates()
    static let repoURL = URL(string: "https://github.com/cfteamoo/orkestro-x")!
    static let apiURL = URL(string: "https://api.github.com/repos/cfteamoo/orkestro-x/releases?per_page=10")!

    struct Release: Equatable {
        var version: String
        var page: URL
        var dmg: URL?
    }

    private(set) var checking = false
    private(set) var available: Release?
    private(set) var statusText = ""

    func check(silent: Bool) {
        guard !checking else { return }
        checking = true
        Task {
            defer { checking = false }
            do {
                var req = URLRequest(url: Self.apiURL, timeoutInterval: 15)
                req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                let (data, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 else { statusText = L.t("updates.githubStatus", code); return }
                guard let latest = Self.newest(try JSONValue.parse(data)) else {
                    statusText = L.t("updates.noReleases")
                    return
                }
                let current = AppModel.shared.version
                if Self.compare(latest.version, current) > 0 {
                    available = latest
                    statusText = L.t("app.updateAvailable", latest.version)
                    if !silent { askDownload(latest) }
                } else {
                    available = nil
                    statusText = L.t("settings.upToDate")
                    if !silent { AppModel.shared.toast(L.t("settings.upToDate")) }
                }
            } catch {
                statusText = L.t("updates.noConnection", error.localizedDescription)
                if !silent { AppModel.shared.toast(statusText, tone: .error) }
            }
        }
    }

    static func newest(_ json: JSONValue) -> Release? {
        let releases = (json.arrayValue ?? []).compactMap { r -> Release? in
            guard r["draft"]?.boolValue != true, let tag = r["tag_name"]?.stringValue,
                let page = r["html_url"]?.stringValue.flatMap(URL.init(string:))
            else { return nil }
            let dmg = (r["assets"]?.arrayValue ?? [])
                .compactMap { $0["browser_download_url"]?.stringValue }
                .first { $0.lowercased().hasSuffix(".dmg") }
                .flatMap(URL.init(string:))
            return Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag, page: page, dmg: dmg)
        }
        return releases.max { compare($0.version, $1.version) < 0 }
    }

    /// 0.10 > 0.9: compared number by number.
    static func compare(_ a: String, _ b: String) -> Int {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }
        let y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p < q ? -1 : 1 }
        }
        return 0
    }

    func askDownload(_ r: Release) {
        let a = NSAlert()
        a.messageText = L.t("app.updateAvailable", r.version)
        a.informativeText = L.t("app.openDownloadPage")
        a.addButton(withTitle: L.t("common.download"))
        a.addButton(withTitle: L.t("common.later"))
        if a.runModal() == .alertFirstButtonReturn { openDownload(r) }
    }

    func openDownload(_ r: Release) { NSWorkspace.shared.open(r.dmg ?? r.page) }
}
#endif
