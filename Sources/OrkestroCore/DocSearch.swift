import Dispatch
import Foundation

/// "Open Documentation": the text file about a server, found in the folders chosen in Settings.
///
/// The files are searched anew every time (nothing is kept between searches, no index): first
/// for the server's saved password, which is told from every other server's; several files hold
/// it — those of them that also hold the server's address; no saved password, or no file holds
/// it — for the address alone. The password is compared as bytes and never leaves this file:
/// it is not logged and is in no message.
///
/// Made quick (1.1-beta3; the first version took 5 s on the owner's folders): files are read on
/// all cores, each once and only in its own encoding; the address is looked for only where it is
/// needed; files that can't be notes (by their type or size) are not read.
public enum DocSearch {
    /// Larger files are not read: notes about a server are a few kilobytes, a large file is a
    /// log or a dump.
    public static let maxFileSize = 256 * 1024

    /// Files of these types are not text and are not read (the rest are told by their content).
    static let skippedTypes: Set<String> = [
        "pdf", "jpg", "jpeg", "png", "gif", "heic", "tif", "tiff", "bmp", "webp", "ico", "icns", "psd", "svg",
        "zip", "rar", "7z", "gz", "tgz", "bz2", "xz", "tar", "dmg", "iso", "img", "pkg", "exe", "dll", "msi", "bin",
        "doc", "docx", "xls", "xlsx", "ppt", "pptx", "odt", "ods", "pages", "numbers",
        "mp3", "mp4", "m4a", "mov", "avi", "mkv", "wav", "sqlite", "db"
    ]

    public enum By: Equatable, Sendable { case password, address }

    public struct Found: Equatable, Sendable {
        /// The files; several: the user chooses, the one changed last comes first.
        public var files: [URL]
        public var by: By
    }

    /// A search with its numbers, for the log.
    public struct Report: Sendable {
        public var found: Found?
        /// Text files read, and their bytes.
        public var files = 0
        public var bytes = 0
        /// Files in a cloud folder that are not on this Mac: reading one would download it.
        public var notDownloaded = 0
        public var seconds = 0.0
        /// Every file met in the folders, and the part of `seconds` the walk through them took.
        public var seen = 0
        public var walkSeconds = 0.0
    }

    /// The files about a server; nil: none found.
    /// - password: the saved password (nil or empty: there is none).
    /// - address: the connection's address as written (an IP address or a name).
    public static func find(password: String?, address: String, folders: [URL]) -> Found? {
        search(password: password, address: address, folders: folders).found
    }

    public static func search(password: String?, address: String, folders: [URL]) -> Report {
        let start = Date()
        var report = Report()
        let passwordNeedles = needles(password ?? "")
        let addressNeedles = needles(address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        guard !passwordNeedles.isEmpty || !addressNeedles.isEmpty else { return report }
        let list = candidates(in: folders)
        report.notDownloaded = list.notDownloaded
        report.seen = list.seen
        report.walkSeconds = Date().timeIntervalSince(start)
        let files = list.files

        // One pass on all cores: is the file text, and does it hold the password.
        var isTextFile = [Bool](repeating: false, count: files.count)
        var hasPassword = [Bool](repeating: false, count: files.count)
        var sizes = [Int](repeating: 0, count: files.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: files.count) { i in
            guard let data = try? Data(contentsOf: files[i]), let kind = encoding(of: data) else { return }
            let hit = holds(data, passwordNeedles, kind, address: false)
            lock.lock()
            isTextFile[i] = true
            hasPassword[i] = hit
            sizes[i] = data.count
            lock.unlock()
        }
        report.files = isTextFile.filter { $0 }.count
        report.bytes = sizes.reduce(0, +)

        func withAddress(_ indices: [Int]) -> [URL] {
            guard !addressNeedles.isEmpty, !indices.isEmpty else { return [] }
            var hit = [Bool](repeating: false, count: indices.count)
            DispatchQueue.concurrentPerform(iterations: indices.count) { k in
                guard let data = try? Data(contentsOf: files[indices[k]]), let kind = encoding(of: data),
                      holds(data, addressNeedles, kind, address: true) else { return }
                lock.lock()
                hit[k] = true
                lock.unlock()
            }
            return indices.indices.filter { hit[$0] }.map { files[indices[$0]] }
        }

        let byPassword = files.indices.filter { hasPassword[$0] }
        if byPassword.count == 1 {
            report.found = Found(files: [files[byPassword[0]]], by: .password)
        } else if byPassword.count > 1 {
            // The address narrows the choice; in none of them: the user chooses among all.
            let both = withAddress(byPassword)
            report.found = Found(files: newestFirst(both.isEmpty ? byPassword.map { files[$0] } : both), by: .password)
        } else {
            let byAddress = withAddress(files.indices.filter { isTextFile[$0] })
            if !byAddress.isEmpty { report.found = Found(files: newestFirst(byAddress), by: .address) }
        }
        report.seconds = Date().timeIntervalSince(start)
        return report
    }

    // MARK: Files

    /// The file changed last first (the fresh notes are more often the ones wanted); files of
    /// one time by path.
    static func newestFirst(_ files: [URL]) -> [URL] {
        guard files.count > 1 else { return files }
        let dated = files.map { ($0, modified($0)) }
        return dated.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.path < $1.0.path }.map(\.0)
    }

    public static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
    }

    /// Every regular file of the folders and their subfolders that may be notes: up to
    /// `maxFileSize`, not of a type that is no text, sorted by path. Hidden files and the insides
    /// of packages (.app, .rtfd) are left out; so are files of a cloud folder that are not
    /// downloaded (counted). A folder given twice, or lying inside another of them, is walked
    /// once — told by the folders' paths, so nothing is worked out per file.
    static func candidates(in folders: [URL]) -> (files: [URL], notDownloaded: Int, seen: Int) {
        let fm = FileManager.default
        var roots: [String] = []
        for path in folders.map({ $0.standardizedFileURL.path }).sorted() where !roots.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
            roots.append(path)
        }
        var out: [URL] = []
        var notDownloaded = 0
        var seen = 0
        for root in roots {
            guard let walk = fm.enumerator(
                at: URL(fileURLWithPath: root, isDirectory: true), includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in walk {
                guard let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), v.isRegularFile == true else { continue }
                seen += 1
                guard !skippedTypes.contains(url.pathExtension.lowercased()),
                      let size = v.fileSize, size > 0, size <= maxFileSize else { continue }
                if isNotDownloaded(url) { notDownloaded += 1 } else { out.append(url) }
            }
        }
        return (out.sorted { $0.path < $1.path }, notDownloaded, seen)
    }

    /// A file of a cloud folder (iCloud Drive and the like) whose content is not on this Mac:
    /// macOS marks it "dataless" and downloads it when it is read.
    static func isNotDownloaded(_ url: URL) -> Bool {
        #if canImport(Darwin)
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return st.st_flags & 0x4000_0000 != 0  // SF_DATALESS
        #else
        return false
        #endif
    }

    enum Encoding: Equatable { case bytes, utf16LittleEndian, utf16BigEndian }

    /// The text's encoding; nil: not text. No zero bytes at the start: UTF-8, Windows-1251 and
    /// the like. UTF-16: by its mark, or by zero bytes at every other place only (a text
    /// without the mark: the high bytes of Latin letters, digits and line ends; a text in
    /// Cyrillic has them at a quarter of the places or more).
    static func encoding(of data: Data) -> Encoding? {
        let head = [UInt8](data.prefix(4096))
        guard head.contains(0) else { return .bytes }
        if head.count >= 2 {
            if head[0] == 0xFF, head[1] == 0xFE { return .utf16LittleEndian }
            if head[0] == 0xFE, head[1] == 0xFF { return .utf16BigEndian }
        }
        var zeros = [0, 0]
        for (i, b) in head.enumerated() where b == 0 { zeros[i % 2] += 1 }
        let half = head.count / 2
        guard half >= 2 else { return nil }
        if zeros[1] * 4 >= half, zeros[0] * 20 <= half { return .utf16LittleEndian }
        if zeros[0] * 4 >= half, zeros[1] * 20 <= half { return .utf16BigEndian }
        return nil
    }

    /// One of the needles of the file's encoding is in the file.
    static func holds(_ data: Data, _ needles: [Needle], _ encoding: Encoding, address: Bool) -> Bool {
        let mine = needles.filter {
            switch encoding {
            case .bytes: return $0.unit == 1
            case .utf16LittleEndian: return $0.unit == 2 && !$0.bigEndian
            case .utf16BigEndian: return $0.unit == 2 && $0.bigEndian
            }
        }
        guard !mine.isEmpty else { return false }
        return data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
            return mine.contains { contains(base, raw.count, $0, address: address) }
        }
    }

    // MARK: Needles

    /// What to look for, as bytes of an encoding; `unit` is the encoding's bytes per character
    /// (for the whole-word check).
    struct Needle: Equatable {
        var bytes: [UInt8]
        var unit: Int
        /// UTF-16 with the high byte first.
        var bigEndian = false
    }

    /// The text in every encoding a notes file may have: UTF-8, UTF-16 (both byte orders) and
    /// Windows-1251 (when it differs from UTF-8, that is, with Cyrillic). Empty text: nothing.
    static func needles(_ text: String) -> [Needle] {
        guard !text.isEmpty else { return [] }
        let utf8 = Array(text.utf8)
        var out = [Needle(bytes: utf8, unit: 1)]
        if let cp = windows1251(text), cp != utf8 { out.append(Needle(bytes: cp, unit: 1)) }
        var le: [UInt8] = []
        var be: [UInt8] = []
        for u in text.utf16 {
            le.append(UInt8(u & 0xFF)); le.append(UInt8(u >> 8))
            be.append(UInt8(u >> 8)); be.append(UInt8(u & 0xFF))
        }
        out.append(Needle(bytes: le, unit: 2))
        out.append(Needle(bytes: be, unit: 2, bigEndian: true))
        return out
    }

    /// The text in Windows-1251; nil: a character the encoding does not have.
    static func windows1251(_ text: String) -> [UInt8]? {
        var out: [UInt8] = []
        for s in text.unicodeScalars {
            switch s.value {
            case 0..<0x80: out.append(UInt8(s.value))
            case 0x410...0x44F: out.append(UInt8(s.value - 0x410 + 0xC0))
            case 0x401: out.append(0xA8)
            case 0x451: out.append(0xB8)
            case 0x2116: out.append(0xB9)
            case 0xA0: out.append(0xA0)
            case 0xAB: out.append(0xAB)
            case 0xBB: out.append(0xBB)
            case 0x2013: out.append(0x96)
            case 0x2014: out.append(0x97)
            default: return nil
            }
        }
        return out
    }

    // MARK: Search

    /// The needle is in the bytes. A password: exactly. An address (its needle is in lower case):
    /// Latin letters in any case, and not as a part of a longer name or number — the character
    /// before and the one after are not Latin letters or digits, so 10.0.0.1 is not found in
    /// 10.0.0.15 and srv1 not in srv10.
    /// The places to compare at are found by the system's memchr on the needle's first byte.
    static func contains(_ hay: UnsafePointer<UInt8>, _ count: Int, _ needle: Needle, address: Bool) -> Bool {
        let n = needle.bytes
        guard !n.isEmpty, count >= n.count else { return false }
        let last = count - n.count
        // An address may begin with a letter in either case (in UTF-16 the letter is the low byte:
        // the first one when the low byte comes first).
        var firsts = [n[0]]
        if address, n[0] >= 0x61, n[0] <= 0x7A, needle.unit == 1 || !needle.bigEndian { firsts.append(n[0] - 0x20) }
        for first in firsts {
            var i = 0
            while i <= last {
                guard let p = memchr(hay + i, Int32(first), last - i + 1) else { break }
                i = UnsafeRawPointer(p) - UnsafeRawPointer(hay)
                if matches(hay, at: i, needle, address: address) {
                    if !address { return true }
                    if !wordCharacter(hay, count, at: i - needle.unit, needle),
                       !wordCharacter(hay, count, at: i + n.count, needle) { return true }
                }
                i += 1
            }
        }
        return false
    }

    private static func matches(_ hay: UnsafePointer<UInt8>, at i: Int, _ needle: Needle, address: Bool) -> Bool {
        let n = needle.bytes
        if !address { return n.withUnsafeBufferPointer { memcmp(hay + i, $0.baseAddress!, n.count) == 0 } }
        var k = 0
        while k < n.count {
            var h = hay[i + k]
            if h >= 0x41, h <= 0x5A {
                // An upper-case Latin letter; in UTF-16 only where it is a character's low byte
                // with a zero high byte.
                if needle.unit == 1 {
                    h += 0x20
                } else if needle.bigEndian ? (k % 2 == 1 && hay[i + k - 1] == 0) : (k % 2 == 0 && hay[i + k + 1] == 0) {
                    h += 0x20
                }
            }
            if h != n[k] { return false }
            k += 1
        }
        return true
    }

    /// The character of the encoding at this place is a Latin letter or a digit.
    private static func wordCharacter(_ hay: UnsafePointer<UInt8>, _ count: Int, at i: Int, _ needle: Needle) -> Bool {
        guard i >= 0, i + needle.unit <= count else { return false }
        let c: UInt8
        if needle.unit == 2 {
            let (low, high) = needle.bigEndian ? (hay[i + 1], hay[i]) : (hay[i], hay[i + 1])
            guard high == 0 else { return false }
            c = low
        } else {
            c = hay[i]
        }
        return (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)
    }
}
