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
    /// The notice of the download in progress (progress reports that come late are dropped).
    @ObservationIgnored private var downloadNotice: UUID?
    /// The script that swaps the app when it quits (an update is ready).
    @ObservationIgnored private var pendingSwap: URL?
    /// Restart was pressed: the new version is opened once it is in place. After Later it is put
    /// in place when the app quits and stays closed.
    @ObservationIgnored private var openAfterSwap = false
    private(set) var available: Release?
    private(set) var statusText = ""
    /// The last check that got an answer.
    @ObservationIgnored private var lastCheck: Date?

    /// A day since the last answer (a check without a network is tried again an hour later).
    var checkIsDue: Bool { lastCheck.map { Date().timeIntervalSince($0) >= 24 * 60 * 60 } ?? true }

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
                lastCheck = Date()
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
                    if !silent {
                        checking = false
                        await askDownload(latest)
                    }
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

    func askDownload(_ r: Release) async {
        let canInstall = r.dmg != nil && r.sha256 != nil
        let a = NSAlert()
        a.messageText = L.t("app.updateAvailable", r.version)
        a.informativeText = canInstall ? L.t("updates.installQuestion") : L.t("app.openDownloadPage")
        a.addButton(withTitle: canInstall ? L.t("updates.install") : L.t("common.download"))
        a.addButton(withTitle: L.t("common.later"))
        guard await a.confirmed() else { return }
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
        let version = r.version
        let notice = AppModel.shared.toast(L.t("updates.downloading", version), sticky: true, bar: .busy)
        Task {
            defer {
                installing = false
                downloadNotice = nil
                AppModel.shared.dismiss(toast: notice)
                TransferProgress.shared.appUpdate(done: 0, total: nil)
            }
            do {
                // Ours from the start: the download is moved here as soon as it is complete.
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("orkestro-update-\(UUID().uuidString).dmg")
                defer { try? FileManager.default.removeItem(at: file) }
                // How far it has got, in the notice and on the Dock icon (0.94).
                downloadNotice = notice
                let code = try await ProgressDownload(to: file) { done, total in
                    Task { @MainActor in Updates.shared.showDownload(notice, version: version, done: done, total: total) }
                }.run(dmg)
                downloadNotice = nil
                guard code == 200 else { throw UpdateError.download(code) }
                TransferProgress.shared.appUpdate(done: 0, total: nil)
                AppModel.shared.updateToast(notice, text: L.t("updates.preparing", version), bar: .busy)
                let staged = try await Task.detached { () throws -> (URL, String) in
                    let data = try Data(contentsOf: file, options: .mappedIfSafe)
                    guard UpdateCheck.sha256Hex(of: data) == sum else { throw UpdateError.checksum }
                    return try Updates.stage(dmg: file, beside: current)
                }.value
                try prepareSwap(staged: staged.0, into: folder.appendingPathComponent(staged.1), replacing: current)
                Log.shared.info("update \(r.version) ready: \(staged.1), the SHA-256 matches")
                AppModel.shared.dismiss(toast: notice)
                let a = NSAlert()
                a.messageText = L.t("updates.readyTitle", r.version)
                a.informativeText = L.t("updates.readyText")
                a.addButton(withTitle: L.t("updates.restart"))
                a.addButton(withTitle: L.t("common.later"))
                // Not terminate() from here: this runs as a task on the main actor, and quitting
                // waits for another task (taking the VPNs down, then the swap) that cannot start
                // until this one ends — 0.90 – 0.91 hung so, "quitting" for good. From the run
                // loop, as ⌘Q comes, the quit goes as usual (0.92).
                if await a.confirmed() {
                    openAfterSwap = true
                    NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
                }
            } catch {
                failed(r, error)
            }
        }
    }

    /// The notice while the update downloads: "12.4 of 31.9 MB (39%)" and a bar, or only the
    /// megabytes so far and a moving bar when the server didn't give the size.
    private func showDownload(_ notice: UUID, version: String, done: Int64, total: Int64) {
        guard downloadNotice == notice else { return }
        if total > 0 {
            let part = Double(min(done, total)) / Double(total)
            AppModel.shared.updateToast(notice, text: L.t("updates.downloadingProgress", version, L.bytes(min(done, total)),
                                                          L.bytes(total), Int(part * 100)), bar: .fraction(part))
            TransferProgress.shared.appUpdate(done: done, total: total)
        } else {
            AppModel.shared.updateToast(notice, text: L.t("updates.downloadingSoFar", version, L.bytes(done)), bar: .busy)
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
        Task { if await a.confirmed() { NSWorkspace.shared.open(r.page) } }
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
            # "open": the app is opened when all is done; anything else: it stays closed.
            wanted="$1"
            start() { if [ "$wanted" = open ]; then open "$1"; fi; }
            exec >> \(q(log.path)) 2>&1
            echo "$(date -u '+%Y-%m-%dT%H:%M:%SZ') update: waiting for the app to quit"
            while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.3; done
            rm -rf \(q(back))
            if ! mv \(q(current.path)) \(q(back)); then
              echo "update: the old app could not be moved aside; it stays"
              start \(q(current.path))
              exit 1
            fi
            if [ \(q(dest.path)) != \(q(current.path)) ] && [ -e \(q(dest.path)) ]; then rm -rf \(q(dest.path)); fi
            if mv \(q(staged.path)) \(q(dest.path)); then
              rm -rf \(q(back))
              echo "update: done"
              start \(q(dest.path))
            else
              echo "update: the new app could not be put in place; the old one is back"
              mv \(q(back)) \(q(current.path))
              start \(q(current.path))
            fi
            rm -f "$0"

            """
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("orkestro-update-\(UUID().uuidString).sh")
        try text.write(to: script, atomically: true, encoding: .utf8)
        pendingSwap = script
    }

    /// The quit after Restart was called off (open connections): the next quit is an ordinary one.
    func quitCancelled() { openAfterSwap = false }

    /// Called as the app quits (applicationShouldTerminate): starts the swap, if an update is
    /// ready. The script runs as a job of its own (`set -m`: its own process group, its parent
    /// shell gone at once), so that nothing ended with the app ends it too.
    func runPendingSwap() {
        guard let script = pendingSwap else { return }
        pendingSwap = nil
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "set -m; /bin/sh \"$0\" \"$1\" </dev/null >/dev/null 2>&1 &", script.path, openAfterSwap ? "open" : "stay"]
        do { try p.run() } catch { Log.shared.warn("update: the swap did not start: \(error)") }
    }
}
/// A download that tells how far it has got: the bytes so far and the size the server gave (0
/// when it gave none), at most ten times a second and once at the end. The file is moved to
/// `destination` as soon as it is complete; `run` returns the HTTP status. Cancelling the task
/// that awaits it cancels the download.
final class ProgressDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Int, Error>?
    private var status = 0
    private var moveError: Error?
    private var lastReport = Date.distantPast

    init(to destination: URL, onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.destination = destination
        self.onProgress = onProgress
    }

    func run(_ url: URL) async throws -> Int {
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        // The session keeps its delegate until it is let go.
        defer { session.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Int, Error>) in
                lock.withLock { continuation = c }
                session.downloadTask(with: url).resume()
            }
        } onCancel: {
            session.invalidateAndCancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let now = Date()
        let report: Bool = lock.withLock {
            guard now.timeIntervalSince(lastReport) >= 0.1 || totalBytesWritten == totalBytesExpectedToWrite else { return false }
            lastReport = now
            return true
        }
        if report { onProgress(totalBytesWritten, max(totalBytesExpectedToWrite, 0)) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The system removes `location` when this returns: move it now.
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        var error: Error?
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch let e {
            error = e
        }
        lock.withLock {
            status = code
            moveError = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (c, code, moved) = lock.withLock { () -> (CheckedContinuation<Int, Error>?, Int, Error?) in
            let c = continuation
            continuation = nil
            return (c, status, moveError)
        }
        if let error { c?.resume(throwing: error) } else if let moved { c?.resume(throwing: moved) } else { c?.resume(returning: code) }
    }
}
#endif
