#if os(macOS)
import AppKit
import Foundation

/// A plain log file for diagnosing connections and VPN: ~/Library/Logs/Orkestro X/orkestro-x.log.
/// No passwords are ever written.
final class Log: @unchecked Sendable {
    static let shared = Log()

    let url: URL
    private let old: URL
    private let queue = DispatchQueue(label: "orkestro-x.log")
    private let formatter: ISO8601DateFormatter
    /// Past this size the file starts over (the one before is kept as .1): two files at most.
    private static let limit = 5_000_000
    /// The file's size, counted here as lines are written (on the queue). It is read from the
    /// disk once, at the start: the app may run for months, and the size used to be looked at
    /// only when it started.
    private var size = 0

    private init() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Orkestro X")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("orkestro-x.log")
        old = dir.appendingPathComponent("orkestro-x.1.log")
        formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
    }

    func info(_ line: String) { write("INFO", line) }
    func warn(_ line: String) { write("WARN", line) }

    private func write(_ level: String, _ line: String) {
        let data = Data("\(formatter.string(from: Date())) \(level) \(line)\n".utf8)
        queue.async { [self] in
            if size > Self.limit {
                try? FileManager.default.removeItem(at: old)
                try? FileManager.default.moveItem(at: url, to: old)
                size = 0
            }
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile()
                h.write(data)
                try? h.close()
            } else {
                try? data.write(to: url)
            }
            size += data.count
        }
    }

    @MainActor
    func reveal() {
        if !FileManager.default.fileExists(atPath: url.path) { info("log opened") }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
#endif
