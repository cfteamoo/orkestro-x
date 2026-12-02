#if os(macOS)
import AppKit
import Foundation

/// A plain log file for diagnosing connections and VPN: ~/Library/Logs/Orkestro X/orkestro-x.log.
/// No passwords are ever written.
final class Log: @unchecked Sendable {
    static let shared = Log()

    let url: URL
    private let queue = DispatchQueue(label: "orkestro-x.log")
    private let formatter: ISO8601DateFormatter

    private init() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Orkestro X")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("orkestro-x.log")
        formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        // Keep the file small: start over past 5 MB (the old one is kept as .1).
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue, size > 5_000_000 {
            let old = dir.appendingPathComponent("orkestro-x.1.log")
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.moveItem(at: url, to: old)
        }
    }

    func info(_ line: String) { write("INFO", line) }
    func warn(_ line: String) { write("WARN", line) }

    private func write(_ level: String, _ line: String) {
        let text = "\(formatter.string(from: Date())) \(level) \(line)\n"
        queue.async { [url] in
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile()
                h.write(Data(text.utf8))
                try? h.close()
            } else {
                try? Data(text.utf8).write(to: url)
            }
        }
    }

    @MainActor
    func reveal() {
        if !FileManager.default.fileExists(atPath: url.path) { info("log opened") }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
#endif
