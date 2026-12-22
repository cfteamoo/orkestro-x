import Foundation

// Remote file browsing (SFTP and FTP): entries, paths, sorting and formatting.
// Same behaviour as Orkestro's src/shared/files.ts.

public enum RemoteKind: String, Sendable, Equatable {
    case dir, file, link
}

public struct RemoteEntry: Sendable, Equatable, Hashable, Identifiable {
    public var name: String
    public var kind: RemoteKind
    /// For links: what the link points at, when known.
    public var linkTo: RemoteKind?
    public var size: Int64
    /// Modification time; nil when the server does not say.
    public var mtime: Date?
    /// "drwxr-xr-x"-style permissions; nil when unknown (most FTP servers).
    public var perms: String?
    public var owner: String?

    public var id: String { name }

    public init(name: String, kind: RemoteKind, linkTo: RemoteKind? = nil, size: Int64 = 0, mtime: Date? = nil,
                perms: String? = nil, owner: String? = nil) {
        self.name = name
        self.kind = kind
        self.linkTo = linkTo
        self.size = size
        self.mtime = mtime
        self.perms = perms
        self.owner = owner
    }

    /// Behaves like a folder: a folder, or a link to one.
    public var isDirLike: Bool { kind == .dir || (kind == .link && linkTo == .dir) }
}

public enum RemoteSortKey: String, Sendable, CaseIterable {
    case name, size, mtime, perms, owner
}

public enum RemotePath {
    /// Line breaks, escape and the other control characters (below U+0020, and U+007F). A name
    /// with one must never be typed into a terminal or put into an FTP command as it is: what
    /// follows the character would run as a command of its own.
    public static func hasControlCharacters(_ s: String) -> Bool {
        s.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    /// Remote paths are POSIX: always "/" and absolute.
    public static func join(_ dir: String, _ name: String) -> String {
        if dir.isEmpty || dir == "/" { return "/" + name }
        return trimSlashes(dir) + "/" + name
    }

    public static func parent(_ p: String) -> String {
        let t = trimSlashes(p)
        guard let i = t.lastIndex(of: "/"), i != t.startIndex else { return "/" }
        return String(t[..<i])
    }

    public static func base(_ p: String) -> String {
        let t = trimSlashes(p)
        if let i = t.lastIndex(of: "/") {
            let b = String(t[t.index(after: i)...])
            return b.isEmpty ? "/" : b
        }
        return t.isEmpty ? "/" : t
    }

    /// Breadcrumbs: [("/", "/"), ("var", "/var"), …].
    public static func crumbs(_ p: String) -> [(name: String, path: String)] {
        var out: [(name: String, path: String)] = [("/", "/")]
        var acc = ""
        for part in p.split(separator: "/") where !part.isEmpty {
            acc += "/" + part
            out.append((String(part), acc))
        }
        return out
    }

    public static func trimSlashes(_ s: String) -> String {
        var t = s
        while t.count > 1 && t.hasSuffix("/") { t.removeLast() }
        return t
    }
}

public enum RemoteFiles {
    /// Folders first (like Finder), then by the key; names compare naturally ("file2" before "file10").
    public static func sorted(_ list: [RemoteEntry], by key: RemoteSortKey, descending: Bool) -> [RemoteEntry] {
        list.sorted { a, b in
            let fa = a.isDirLike ? 0 : 1
            let fb = b.isDirLike ? 0 : 1
            if fa != fb { return fa < fb }
            var c: ComparisonResult = .orderedSame
            switch key {
            case .size: c = a.size < b.size ? .orderedAscending : a.size > b.size ? .orderedDescending : .orderedSame
            case .mtime:
                let x = a.mtime?.timeIntervalSince1970 ?? 0
                let y = b.mtime?.timeIntervalSince1970 ?? 0
                c = x < y ? .orderedAscending : x > y ? .orderedDescending : .orderedSame
            case .perms: c = (a.perms ?? "").compare(b.perms ?? "")
            case .owner: c = (a.owner ?? "").localizedStandardCompare(b.owner ?? "")
            case .name: break
            }
            if c == .orderedSame { c = naturalCompare(a.name, b.name) }
            return descending ? c == .orderedDescending : c == .orderedAscending
        }
    }

    /// Natural, case-insensitive name order (numbers by value).
    public static func naturalCompare(_ a: String, _ b: String) -> ComparisonResult {
        a.compare(b, options: [.caseInsensitive, .numeric, .diacriticInsensitive, .widthInsensitive])
    }

    /// Hidden files start with a dot.
    public static func visible(_ list: [RemoteEntry], showHidden: Bool) -> [RemoteEntry] {
        showHidden ? list : list.filter { !$0.name.hasPrefix(".") }
    }

    /// A file or folder name the user typed: no slashes, not "." or "..".
    public static func validName(_ name: String) -> Bool {
        let n = name.trimmingCharacters(in: .whitespaces)
        return !n.isEmpty && n != "." && n != ".." && !n.contains("/") && !RemotePath.hasControlCharacters(n)
    }

    /// POSIX mode → "drwxr-xr-x" (setuid/setgid/sticky shown as s/S, t/T like ls).
    public static func modeString(_ mode: UInt) -> String {
        let type: Character
        switch mode & 0o170000 {
        case 0o040000: type = "d"
        case 0o120000: type = "l"
        default: type = "-"
        }
        var chars: [Character] = [type]
        let bits: [Character] = ["r", "w", "x"]
        for i in 0..<9 { chars.append(mode & (1 << UInt(8 - i)) != 0 ? bits[i % 3] : "-") }
        func set(_ pos: Int, _ flag: UInt, _ ch: Character) {
            guard mode & flag != 0 else { return }
            chars[pos] = chars[pos] == "x" ? ch : Character(ch.uppercased())
        }
        set(3, 0o4000, "s")
        set(6, 0o2000, "s")
        set(9, 0o1000, "t")
        return String(chars)
    }

    /// "rwxr-xr-x" or "drwxr-xr-x" → "755" (for the permissions sheet).
    public static func permsToOctal(_ perms: String) -> String {
        let p = Array(perms.count == 10 ? String(perms.dropFirst()) : perms)
        var out = ""
        for g in 0..<3 {
            let t = p.count >= g * 3 + 3 ? Array(p[(g * 3)..<(g * 3 + 3)]) : ["-", "-", "-"]
            let v = (t[0] == "r" ? 4 : 0) + (t[1] == "w" ? 2 : 0) + ("xst".contains(t[2]) ? 1 : 0)
            out += String(v)
        }
        return out
    }

    /// "644" / "0755" → mode bits, or nil when it is not a valid octal mode.
    public static func parseOctal(_ text: String) -> UInt? {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard (3...4).contains(t.count), t.allSatisfy({ ("0"..."7").contains($0) }) else { return nil }
        return UInt(t, radix: 8)
    }

    /// Owner from an SFTP `ls -l`-style longname: "-rw-r--r--  1 root  wheel  4100 Nov  3 08:55 nginx.conf".
    public static func owner(fromLongname longname: String) -> String? {
        let parts = longname.split(whereSeparator: { $0 == " " || $0 == "\t" })
        return parts.count >= 4 ? String(parts[2]) : nil
    }

    /// A name not taken in the folder: "file.txt" → "file (2).txt".
    public static func freeName(_ name: String, taken: (String) -> Bool) -> String {
        if !taken(name) { return name }
        let dot = name.lastIndex(of: ".")
        let stem: String
        let ext: String
        if let dot, dot != name.startIndex {
            stem = String(name[..<dot])
            ext = String(name[dot...])
        } else {
            stem = name
            ext = ""
        }
        var i = 2
        while true {
            let n = "\(stem) (\(i))\(ext)"
            if !taken(n) { return n }
            i += 1
        }
    }

    /// The name a local file gets on a server. macOS may hold «й», «ё» or "é" in two parts, the
    /// letter and its mark; servers and other systems write it as one character. Sent as it is,
    /// the name looks the same there and is another one: it is not found by typing it, and
    /// "Replace" made a second file beside the first. So it is sent with whole characters — or
    /// exactly as the server has it, when `there` (the remote folder's names, asked for only
    /// when the name can be written in two ways) already holds it.
    public static func nameOnServer(_ local: String, there: () -> [String]) -> String {
        let whole = local.precomposedStringWithCanonicalMapping
        if whole.utf8.elementsEqual(whole.decomposedStringWithCanonicalMapping.utf8) { return whole }
        // Swift compares by the characters: both ways of writing are equal here.
        let same = there().filter { $0 == whole }
        if same.contains(where: { $0.utf8.elementsEqual(whole.utf8) }) { return whole }
        return same.first ?? whole
    }

    /// Remote names can't contain "/", but keep local names safe anyway.
    public static func safeLocalName(_ name: String) -> String {
        let bad: Set<Character> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|", "\0"]
        let n = String(name.map { bad.contains($0) ? "_" : $0 })
        return n.isEmpty || n == "." || n == ".." ? "_" : n
    }

    /// Double click (setting "auto") downloads these instead of opening them in the text editor.
    public static func isBinary(_ name: String) -> Bool {
        binaryExtensions.contains((name.lowercased() as NSString).pathExtension)
    }

    static let binaryExtensions: Set<String> = [
        "zip", "gz", "tgz", "tar", "bz2", "xz", "7z", "rar", "zst", "iso", "img", "dmg", "exe", "msi", "bin", "so",
        "dll", "jar", "war", "deb", "rpm", "apk", "png", "jpg", "jpeg", "gif", "webp", "bmp", "ico", "pdf", "mp3",
        "mp4", "mov", "avi", "mkv", "wav", "flac", "woff", "woff2", "ttf", "otf", "sqlite", "db"
    ]
}
