import Foundation

/// "Open Documentation": the text file about a server, found in the folders chosen in Settings.
///
/// The files are searched anew every time (nothing is kept between searches, no index): first
/// for the server's saved password, which is told from every other server's; several files hold
/// it — those of them that also hold the server's address; no saved password, or no file holds
/// it — for the address alone. The password is compared as bytes and never leaves this file:
/// it is not logged and is in no message.
public enum DocSearch {
    /// Larger files are not read: notes about a server are small, a large file is a log or a dump.
    public static let maxFileSize = 5 * 1024 * 1024

    public enum By: Equatable, Sendable { case password, address }

    public struct Found: Equatable, Sendable {
        /// The files, sorted by path; several: the user chooses.
        public var files: [URL]
        public var by: By
    }

    /// The files about a server; nil: none found.
    /// - password: the saved password (nil or empty: there is none).
    /// - address: the connection's address as written (an IP address or a name).
    public static func find(password: String?, address: String, folders: [URL]) -> Found? {
        let passwordNeedles = needles(password ?? "")
        let addressNeedles = needles(address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        guard !passwordNeedles.isEmpty || !addressNeedles.isEmpty else { return nil }
        var withPassword: [URL] = []
        var withBoth: [URL] = []
        var withAddress: [URL] = []
        for url in textFiles(in: folders) {
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), isText(data) else { continue }
            let bytes = [UInt8](data)
            let hasAddress = addressNeedles.contains { contains(bytes, $0, address: true) }
            if passwordNeedles.contains(where: { contains(bytes, $0, address: false) }) {
                withPassword.append(url)
                if hasAddress { withBoth.append(url) }
            } else if hasAddress {
                withAddress.append(url)
            }
        }
        if withPassword.count == 1 { return Found(files: withPassword, by: .password) }
        if withPassword.count > 1 {
            // The address narrows the choice; in none of them: the user chooses among all.
            return Found(files: withBoth.isEmpty ? withPassword : withBoth, by: .password)
        }
        return withAddress.isEmpty ? nil : Found(files: withAddress, by: .address)
    }

    // MARK: Files

    /// Every regular file of the folders and their subfolders, up to `maxFileSize`, once each,
    /// sorted by path. Hidden files and the insides of packages (.app, .rtfd) are left out.
    static func textFiles(in folders: [URL]) -> [URL] {
        let fm = FileManager.default
        var seen = Set<String>()
        var out: [URL] = []
        for folder in folders {
            guard let walk = fm.enumerator(
                at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in walk {
                guard let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      v.isRegularFile == true, let size = v.fileSize, size > 0, size <= maxFileSize else { continue }
                if seen.insert(url.standardizedFileURL.path).inserted { out.append(url) }
            }
        }
        return out.sorted { $0.path < $1.path }
    }

    /// Text: no zero bytes at the start (UTF-8, Windows-1251 and the like), or UTF-16 — by its
    /// mark, or by zero bytes at every other place only (a text without the mark).
    static func isText(_ data: Data) -> Bool {
        let head = [UInt8](data.prefix(4096))
        guard head.contains(0) else { return true }
        if head.count >= 2, (head[0] == 0xFF && head[1] == 0xFE) || (head[0] == 0xFE && head[1] == 0xFF) { return true }
        var zeros = [0, 0]
        for (i, b) in head.enumerated() where b == 0 { zeros[i % 2] += 1 }
        let half = head.count / 2
        guard half >= 2 else { return false }
        // Zeros on one side only (the high bytes of Latin letters, digits and line ends; a text
        // in Cyrillic has them at a quarter of the places or more), next to none on the other.
        return (zeros[0] * 4 >= half && zeros[1] * 20 <= half) || (zeros[1] * 4 >= half && zeros[0] * 20 <= half)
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
    static func contains(_ hay: [UInt8], _ needle: Needle, address: Bool) -> Bool {
        let n = needle.bytes
        guard !n.isEmpty, hay.count >= n.count else { return false }
        let last = hay.count - n.count
        var i = 0
        while i <= last {
            var k = 0
            while k < n.count {
                var h = hay[i + k]
                if address, h >= 0x41, h <= 0x5A {
                    // An upper-case Latin letter; in UTF-16 only where it is a character's low
                    // byte with a zero high byte.
                    if needle.unit == 1 {
                        h += 0x20
                    } else if needle.bigEndian ? (k % 2 == 1 && hay[i + k - 1] == 0) : (k % 2 == 0 && hay[i + k + 1] == 0) {
                        h += 0x20
                    }
                }
                if h != n[k] { break }
                k += 1
            }
            if k == n.count {
                if !address { return true }
                if !wordCharacter(hay, at: i - needle.unit, needle), !wordCharacter(hay, at: i + n.count, needle) { return true }
            }
            i += 1
        }
        return false
    }

    /// The character of the encoding at this place is a Latin letter or a digit.
    private static func wordCharacter(_ hay: [UInt8], at i: Int, _ needle: Needle) -> Bool {
        guard i >= 0, i + needle.unit <= hay.count else { return false }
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
