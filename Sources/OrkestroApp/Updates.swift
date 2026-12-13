#if os(macOS)
import AppKit
import Observation
import OrkestroCore

/// Update check against GitHub Releases of cfteamoo/orkestro-x: releases for everyone, and the
/// betas between them when the "Get beta versions" setting is on (UpdateCheck). "Update"
/// downloads the .dmg, checks its SHA-256 against the release's text and copies the app out of
/// it beside this one; when the app quits, a small script puts it in this one's place and opens
/// it (0.90, as Orkestro W does it). Without a sum in the text, or where the app's folder can't
/// be written to, the .dmg is only opened, as before.
@MainActor
@Observable
final class Updates {
    static let shared = Updates()
    static let repoURL = URL(string: "https://github.com/cfteamoo/orkestro-x")!
    static let apiURL = URL(string: "https://api.github.com/repos/cfteamoo/orkestro-x/releases?per_page=30")!

    typealias Release = UpdateCheck.Release

    private(set) var checking = false
    private(set) var installing = false
    /// The script that swaps the app when it quits (an update is ready).
    @ObservationIgnored private var pendingSwap: URL?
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
        let canInstall = r.dmg != nil && r.sha256 != nil
        let a = NSAlert()
        a.messageText = L.t("app.updateAvailable", r.version)
        a.informativeText = canInstall ? L.t("updates.installQuestion") : L.t("app.openDownloadPage")
        a.addButton(withTitle: canInstall ? L.t("updates.install") : L.t("common.download"))
        a.addButton(withTitle: L.t("common.later"))
        guard a.runModal() == .alertFirstButtonReturn else { return }
        if canInstall { install(r) } else { openDownload(r) }
    }

    func openDownload(_ r: Release) { NSWorkspace.shared.open(r.dmg ?? r.page) }

    enum UpdateError: Error {
        case download(Int), checksum, noApp, notWritable, tool(String)
    }

    func install(_ r: Release) {
        guard !installing, let dmg = r.dmg, let sum = r.sha256 else { return openDownload(r) }
        let current = Bundle.main.bundleURL
        let folder = current.deletingLastPathComponent()
        guard current.pathExtension == "app", FileManager.default.isWritableFile(atPath: folder.path) else {
            return failed(r, UpdateError.notWritable)
        }
        installing = true
        let notice = AppModel.shared.toast(L.t("updates.downloading", r.version), sticky: true)
        Task {
            defer {
                installing = false
                AppModel.shared.dismiss(toast: notice)
            }
            do {
                let (downloaded, resp) = try await URLSession.shared.download(from: dmg)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 else { throw UpdateError.download(code) }
                // Ours from here on: the system may take its temporary file away.
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("orkestro-update-\(UUID().uuidString).dmg")
                try FileManager.default.moveItem(at: downloaded, to: file)
                defer { try? FileManager.default.removeItem(at: file) }
                let staged = try await Task.detached { () throws -> (URL, String) in
                    let data = try Data(contentsOf: file, options: .mappedIfSafe)
                    guard UpdateCheck.sha256Hex(of: data) == sum else { throw UpdateError.checksum }
                    return try Updates.stage(dmg: file, beside: current)
                }.value
                try prepareSwap(staged: staged.0, into: folder.appendingPathComponent(staged.1), replacing: current)
                Log.shared.info("update \(r.version) ready: \(staged.1), the SHA-256 matches")
                let a = NSAlert()
                a.messageText = L.t("updates.readyTitle", r.version)
                a.informativeText = L.t("updates.readyText")
                a.addButton(withTitle: L.t("updates.restart"))
                a.addButton(withTitle: L.t("common.later"))
                // Not terminate() from here: this runs as a task on the main actor, and quitting
                // waits for another task (taking the VPNs down, then the swap) that cannot start
                // until this one ends — 0.90 – 0.91 hung so, "quitting" for good. From the run
                // loop, as ⌘Q comes, the quit goes as usual (0.92).
                if a.runModal() == .alertFirstButtonReturn {
                    NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
                }
            } catch {
                failed(r, error)
            }
        }
    }

    private func failed(_ r: Release, _ error: Error) {
        let why: String
        switch error as? UpdateError {
        case .checksum?: why = L.t("updates.errChecksum")
        case .notWritable?: why = L.t("updates.errNotWritable")
        case .noApp?: why = L.t("updates.errNoApp")
        case .download(let code)?: why = L.t("updates.githubStatus", code)
        case .tool(let text)?: why = text
        case nil: why = error.localizedDescription
        }
        Log.shared.warn("update \(r.version) not installed: \(why)")
        let a = NSAlert()
        a.messageText = L.t("updates.failedTitle")
        a.informativeText = why
        a.addButton(withTitle: L.t("updates.openPage"))
        a.addButton(withTitle: L.t("common.cancel"))
        if a.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(r.page) }
    }

    /// Mounts the .dmg, copies the app in it beside `current` under a hidden name and lets the
    /// .dmg go. Returns the copy and the name the app has in the .dmg ("Orkestro.app").
    nonisolated static func stage(dmg: URL, beside current: URL) throws -> (URL, String) {
        let fm = FileManager.default
        let mount = fm.temporaryDirectory.appendingPathComponent("Orkestro update \(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        try run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-noautoopen", "-noverify", "-mountpoint", mount.path])
        defer {
            _ = try? run("/usr/bin/hdiutil", ["detach", mount.path, "-force"])
            try? fm.removeItem(at: mount)
        }
        guard let app = try fm.contentsOfDirectory(at: mount, includingPropertiesForKeys: nil)
            .first(where: { $0.pathExtension == "app" }) else { throw UpdateError.noApp }
        let staged = current.deletingLastPathComponent().appendingPathComponent(".\(app.lastPathComponent).update", isDirectory: true)
        try? fm.removeItem(at: staged)
        try run("/usr/bin/ditto", [app.path, staged.path])
        return (staged, app.lastPathComponent)
    }

    @discardableResult
    nonisolated static func run(_ tool: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        guard p.terminationStatus == 0 else { throw UpdateError.tool("\(URL(fileURLWithPath: tool).lastPathComponent): \(text)") }
        return text
    }

    /// The script run as the app quits: it waits for the app to end, moves the old app aside,
    /// puts the new one in place (under the name it has in the .dmg, should that ever differ)
    /// and opens it; whatever fails, the old one is opened again. What it does goes to
    /// ~/Library/Logs/Orkestro/update.log.
    private func prepareSwap(staged: URL, into dest: URL, replacing current: URL) throws {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let back = current.path + ".previous"
        let log = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Orkestro/update.log")
        let text = """
            #!/bin/sh
            trap '' HUP TERM
            exec >> \(q(log.path)) 2>&1
            echo "$(date -u '+%Y-%m-%dT%H:%M:%SZ') update: waiting for the app to quit"
            while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.3; done
            rm -rf \(q(back))
            if ! mv \(q(current.path)) \(q(back)); then
              echo "update: the old app could not be moved aside; it is opened again"
              open \(q(current.path))
              exit 1
            fi
            if [ \(q(dest.path)) != \(q(current.path)) ] && [ -e \(q(dest.path)) ]; then rm -rf \(q(dest.path)); fi
            if mv \(q(staged.path)) \(q(dest.path)); then
              rm -rf \(q(back))
              echo "update: done"
              open \(q(dest.path))
            else
              echo "update: the new app could not be put in place; the old one is opened again"
              mv \(q(back)) \(q(current.path))
              open \(q(current.path))
            fi
            rm -f "$0"

            """
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("orkestro-update-\(UUID().uuidString).sh")
        try text.write(to: script, atomically: true, encoding: .utf8)
        pendingSwap = script
    }

    /// Called as the app quits (applicationShouldTerminate): starts the swap, if an update is
    /// ready. The script runs as a job of its own (`set -m`: its own process group, its parent
    /// shell gone at once), so that nothing ended with the app ends it too.
    func runPendingSwap() {
        guard let script = pendingSwap else { return }
        pendingSwap = nil
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "set -m; /bin/sh \"$0\" </dev/null >/dev/null 2>&1 &", script.path]
        do { try p.run() } catch { Log.shared.warn("update: the swap did not start: \(error)") }
    }
}
#endif
