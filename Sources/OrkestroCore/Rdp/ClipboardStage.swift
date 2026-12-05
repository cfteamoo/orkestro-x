import Foundation

/// Files copied on the Mac, made ready for the RDP helper.
///
/// The helper runs in a sandbox and can read one folder only (the clipboard folder). So the app
/// puts a copy of what was copied in Finder there and gives the helper those paths. On the
/// Mac's own disk a copy is a clone: made at once, taking no room. From another disk it is a
/// real copy and takes its time.
public enum ClipboardStage {
    public struct Result: Sendable, Equatable {
        /// The folder made for this set (nil when nothing had to be copied).
        public var dir: URL?
        /// What the helper is given, in the order of the copied items.
        public var paths: [String]
    }

    /// Is `url` inside `root` (links resolved: /var and /private/var are the same place)?
    public static func isInside(_ url: URL, _ root: URL) -> Bool {
        let r = root.resolvingSymlinksInPath().standardizedFileURL.path
        let p = url.resolvingSymlinksInPath().standardizedFileURL.path
        return p.hasPrefix(r.hasSuffix("/") ? r : r + "/")
    }

    /// Copy `urls` into a new folder under `root`: root/out-<id>/<n>/<name>, one numbered folder
    /// per item, so that two items of the same name stay apart and each keeps its name.
    /// Items already under `root` (files a server sent) are passed as they are.
    /// An item that cannot be copied is left out.
    public static func stage(_ urls: [URL], in root: URL, id: String = UUID().uuidString) -> Result {
        let fm = FileManager.default
        let dir = root.appendingPathComponent("out-" + id, isDirectory: true)
        var made = false
        var paths: [String] = []
        for (i, url) in urls.enumerated() {
            if isInside(url, root) {
                paths.append(url.path)
                continue
            }
            let slot = dir.appendingPathComponent(String(i), isDirectory: true)
            let target = slot.appendingPathComponent(url.lastPathComponent)
            do {
                try fm.createDirectory(at: slot, withIntermediateDirectories: true)
                made = true
                try fm.copyItem(at: url, to: target)
                paths.append(target.path)
            } catch {
                try? fm.removeItem(at: slot)
            }
        }
        if made, (try? fm.contentsOfDirectory(atPath: dir.path))?.isEmpty ?? true {
            try? fm.removeItem(at: dir)
            made = false
        }
        return Result(dir: made ? dir : nil, paths: paths)
    }
}
