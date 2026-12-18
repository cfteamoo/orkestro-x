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
    /// Larger files are not read: notes about a server are a few kilobytes; 1 MB leaves room for
    /// one large file about many servers (it was 256 KB while files of every type were read).
    public static let maxFileSize = 1024 * 1024

    /// Files of these types are not text and are not read (the rest are told by their content).
    static let skippedTypes: Set<String> = [
        "pdf", "jpg", "jpeg", "png", "gif", "heic", "tif", "tiff", "bmp", "webp", "ico", "icns", "psd", "svg",
        "zip", "rar", "7z", "gz", "tgz", "bz2", "xz", "tar", "dmg", "iso", "img", "pkg", "exe", "dll", "msi", "bin",
        "doc", "docx", "xls", "xlsx", "ppt", "pptx", "odt", "ods", "pages", "numbers",
        "mp3", "mp4", "m4a", "mov", "avi", "mkv", "wav", "sqlite", "db"
    ]

    /// Folders of these types are one document or program to the user (packages): not entered.
    static let packageTypes: Set<String> = [
        "app", "rtfd", "bundle", "framework", "plugin", "kext", "photoslibrary", "xcodeproj", "xcworkspace",
        "pkg", "mpkg", "sparsebundle", "dsym", "pages", "numbers", "key", "download"
    ]

    public enum By: Equatable, Sendable { case password, address }

    /// A file that fits, and what of the server it holds. The address counts in the file's text
    /// and in its path too (the names of the file and of its folders, from the chosen folder
    /// down): the owner's folders are named by their servers' addresses.
    public struct Match: Equatable, Sendable {
        public var url: URL
        public var password: Bool
        public var address: Bool
    }

    public struct Found: Equatable, Sendable {
        /// Several: the user chooses. Files with the password and the address alone when there
        /// are such; else the files with the password, then the files with the address. Among
        /// equals the one changed last is first.
        public var matches: [Match]
        public var by: By
        public var files: [URL] { matches.map(\.url) }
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
    /// - types: the file types to look in ("txt", "md"); none: every text file.
    public static func find(password: String?, address: String, folders: [URL], types: [String] = []) -> Found? {
        search(password: password, address: address, folders: folders, types: types).found
    }

    /// The types of the setting "txt, md": split at commas, spaces and semicolons, without the
    /// dot or "*." before them, in lower case, each once. "*" or nothing: every text file.
    public static func types(_ text: String) -> [String] {
        var out: [String] = []
        for part in text.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == " " || $0.isNewline }) {
            let type = part.drop { $0 == "*" || $0 == "." }.lowercased()
            if !type.isEmpty, !out.contains(type) { out.append(type) }
        }
        return out
    }

    public static func search(password: String?, address: String, folders: [URL], types: [String] = []) -> Report {
        let start = Date()
        var report = Report()
        let passwordNeedles = needles(password ?? "")
        let addressNeedles = needles(address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        guard !passwordNeedles.isEmpty || !addressNeedles.isEmpty else { return report }
        let list = candidates(in: folders, types: Set(types))
        report.notDownloaded = list.notDownloaded
        report.seen = list.seen
        report.walkSeconds = Date().timeIntervalSince(start)
        let files = list.files

        // One pass on all cores, each file read once: is it text, does it hold the password,
        // does it (or its path) hold the address.
        var isTextFile = [Bool](repeating: false, count: files.count)
        var hasPassword = [Bool](repeating: false, count: files.count)
        var hasAddress = [Bool](repeating: false, count: files.count)
        var sizes = [Int](repeating: 0, count: files.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: files.count) { i in
            let url = URL(fileURLWithPath: files[i].path)
            guard let data = try? Data(contentsOf: url), let kind = encoding(of: data) else { return }
            let withPassword = holds(data, passwordNeedles, kind, address: false)
            let withAddress = holds(data, addressNeedles, kind, address: true)
                || holds(Data(files[i].inside.utf8), addressNeedles, .bytes, address: true)
            lock.lock()
            isTextFile[i] = true
            hasPassword[i] = withPassword
            hasAddress[i] = withAddress
            sizes[i] = data.count
            lock.unlock()
        }
        report.files = isTextFile.filter { $0 }.count
        report.bytes = sizes.reduce(0, +)

        func listed(_ indices: [Int]) -> [Match] {
            newestFirst(indices.map { Match(url: URL(fileURLWithPath: files[$0].path), password: hasPassword[$0], address: hasAddress[$0]) })
        }
        let byPassword = files.indices.filter { hasPassword[$0] }
        let byAddress = files.indices.filter { isTextFile[$0] && hasAddress[$0] && !hasPassword[$0] }
        if !byPassword.isEmpty {
            // The files with the password and the address alone, when there are such (one: it
            // opens at once). None — the password is written down for several servers, or its
            // one file is about another server: the files with the password first, then the
            // files with the address among all the others (the owner's order), each marked with
            // what it holds; a file with the password alone and no file with the address opens
            // at once (nothing to choose from).
            let both = byPassword.filter { hasAddress[$0] }
            report.found = Found(matches: both.isEmpty ? listed(byPassword) + listed(byAddress) : listed(both), by: .password)
        } else if !byAddress.isEmpty {
            report.found = Found(matches: listed(byAddress), by: .address)
        }
        report.seconds = Date().timeIntervalSince(start)
        return report
    }

    // MARK: Files

    /// The file changed last first (the fresh notes are more often the ones wanted); files of
    /// one time by path.
    static func newestFirst(_ found: [Match]) -> [Match] {
        guard found.count > 1 else { return found }
        let dated = found.map { ($0, modified($0.url)) }
        return dated.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.url.path < $1.0.url.path }.map(\.0)
    }

    public static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
    }

    /// A file that may be notes: its full path, and its path from the chosen folder down, that
    /// folder's name first ("Servers/Acme 10.0.0.5/Config.txt").
    struct Candidate: Equatable {
        var path: String
        var inside: String
    }

    /// Every regular file of the folders and their subfolders that may be notes: up to
    /// `maxFileSize`, of the given types (none given: not of a type that is no text), sorted by path. Hidden files (a name with a
    /// dot first, or hidden in Finder) and the insides of packages are left out; so are files of
    /// a cloud folder that are not downloaded (counted). A folder given twice, or lying inside
    /// another of them, is walked once.
    ///
    /// The folders are read as `ls` reads them (readdir), the folders of one depth on all cores,
    /// and a file is asked for its size only when its type may be text: FileManager's walk,
    /// which makes an object and asks the properties of every file on one core, took 0.77 s of
    /// a 0.85 s search for the owner's 11 108 files (1.1-beta4).
    static func candidates(in folders: [URL], types: Set<String> = []) -> (files: [Candidate], notDownloaded: Int, seen: Int) {
        var roots: [String] = []
        for path in folders.map({ $0.standardizedFileURL.path }).sorted() where !roots.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
            roots.append(path)
        }
        var out: [Candidate] = []
        var notDownloaded = 0
        var seen = 0
        let lock = NSLock()
        var level = roots.map { Candidate(path: $0, inside: ($0 as NSString).lastPathComponent) }
        while !level.isEmpty {
            let dirs = level
            var next: [Candidate] = []
            DispatchQueue.concurrentPerform(iterations: dirs.count) { i in
                let found = list(dirs[i], types: types)
                lock.lock()
                out += found.files
                next += found.folders
                notDownloaded += found.notDownloaded
                seen += found.seen
                lock.unlock()
            }
            level = next
        }
        return (out.sorted { $0.path < $1.path }, notDownloaded, seen)
    }

    /// One folder: its files that may be notes and its subfolders to walk.
    private static func list(_ dir: Candidate, types: Set<String>) -> (files: [Candidate], folders: [Candidate], notDownloaded: Int, seen: Int) {
        var files: [Candidate] = []
        var folders: [Candidate] = []
        var notDownloaded = 0
        var seen = 0
        guard let handle = opendir(dir.path) else { return (files, folders, 0, 0) }
        defer { closedir(handle) }
        while let entry = readdir(handle) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
            }
            // Hidden, and "." and "..".
            guard !name.isEmpty, !name.hasPrefix(".") else { continue }
            let path = dir.path + "/" + name
            // The entry's kind as readdir tells it (4: a folder, 8: a regular file, 0: not
            // told — then the file itself is asked). A link is neither: not followed.
            var kind = Int(entry.pointee.d_type)
            var st = stat()
            var asked = false
            if kind == 0 {
                guard lstat(path, &st) == 0 else { continue }
                asked = true
                let format = Int(st.st_mode) & 0o170000
                kind = format == 0o040000 ? 4 : (format == 0o100000 ? 8 : 0)
            }
            let type = fileType(name)
            if kind == 4 {
                if !packageTypes.contains(type) { folders.append(Candidate(path: path, inside: dir.inside + "/" + name)) }
                continue
            }
            guard kind == 8 else { continue }
            seen += 1
            // The types of the setting alone; none set: everything but what is known to be no text.
            guard types.isEmpty ? !skippedTypes.contains(type) : types.contains(type) else { continue }
            if !asked { guard lstat(path, &st) == 0 else { continue } }
            #if canImport(Darwin)
            // Hidden in Finder.
            if st.st_flags & 0x8000 != 0 { continue }
            #endif
            let size = Int(st.st_size)
            guard size > 0, size <= maxFileSize else { continue }
            #if canImport(Darwin)
            // A file of a cloud folder (iCloud Drive and the like) whose content is not on this
            // Mac: macOS marks it "dataless" (SF_DATALESS) and downloads it when it is read.
            if st.st_flags & 0x4000_0000 != 0 { notDownloaded += 1; continue }
            #endif
            files.append(Candidate(path: path, inside: dir.inside + "/" + name))
        }
        return (files, folders, notDownloaded, seen)
    }

    /// "txt" of "Notes.TXT"; nothing for a name without a dot inside it.
    static func fileType(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return name[name.index(after: dot)...].lowercased()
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
