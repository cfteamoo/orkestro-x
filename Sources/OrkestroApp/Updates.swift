#if os(macOS)
import AppKit
import Observation
import OrkestroCore

/// Update check against GitHub Releases of cfteamoo/orkestro-x: releases for everyone, and the
/// betas between them when the "Get beta versions" setting is on (UpdateCheck). Opens the .dmg
/// link; installing stays with the user.
@MainActor
@Observable
final class Updates {
    static let shared = Updates()
    static let repoURL = URL(string: "https://github.com/cfteamoo/orkestro-x")!
    static let apiURL = URL(string: "https://api.github.com/repos/cfteamoo/orkestro-x/releases?per_page=30")!

    typealias Release = UpdateCheck.Release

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
                let all = UpdateCheck.releases(try JSONValue.parse(data))
                guard !all.isEmpty else {
                    statusText = L.t("updates.noReleases")
                    return
                }
                // Betas (the builds between releases) only for those who asked for them, and
                // never a build that needs a newer macOS than this Mac has.
                let latest = UpdateCheck.newest(all, betas: AppModel.shared.settings.bool("betaUpdates"),
                                                macOS: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
                let current = AppModel.shared.version
                if let latest, UpdateCheck.compare(latest.version, current) > 0 {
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
