import Foundation

/// Directory listings from FTP servers: MLSD (machine format), Unix `ls -l` and Windows/IIS.
public enum FtpListing {
    /// One MLSD line: "type=file;size=12;modify=20240115103000;UNIX.mode=0644; name".
    public static func parseMlsd(_ line: String) -> RemoteEntry? {
        guard let sp = line.firstIndex(of: " ") else { return nil }
        let facts = line[..<sp]
        let name = String(line[line.index(after: sp)...])
        guard !name.isEmpty else { return nil }
        var kind: RemoteKind = .file
        var size: Int64 = 0
        var mtime: Date?
        var perms: String?
        var owner: String?
        var isDir = false
        for f in facts.split(separator: ";") {
            guard let eq = f.firstIndex(of: "=") else { continue }
            let k = f[..<eq].lowercased()
            let v = String(f[f.index(after: eq)...])
            switch k {
            case "type":
                let t = v.lowercased()
                if t == "cdir" || t == "pdir" { return nil }
                if t == "dir" { kind = .dir; isDir = true }
                else if t.contains("symlink") || t.contains("slink") { kind = .link }
            case "size", "sizd": size = Int64(v) ?? 0
            case "modify": mtime = mlsdTime(v)
            case "unix.mode":
                if let m = UInt(v, radix: 8) {
                    let typeBits: UInt = kind == .link ? 0o120000 : isDir ? 0o040000 : 0o100000
                    perms = RemoteFiles.modeString(typeBits | m)
                }
            case "unix.owner", "unix.ownername": owner = v
            default: break
            }
        }
        if name == "." || name == ".." { return nil }
        // Fix the type letter when "type" came after "UNIX.mode".
        if let p = perms, let first = p.first {
            let want: Character = kind == .dir ? "d" : kind == .link ? "l" : "-"
            if first != want { perms = String(want) + p.dropFirst() }
        }
        return RemoteEntry(name: name, kind: kind, size: size, mtime: mtime, perms: perms, owner: owner)
    }

    /// "20240115103000" or "20240115103000.123" (UTC).
    static func mlsdTime(_ s: String) -> Date? {
        let digits = s.prefix(14)
        guard digits.count == 14, digits.allSatisfy(\.isNumber) else { return nil }
        var c = DateComponents()
        let a = Array(digits)
        func n(_ r: Range<Int>) -> Int { Int(String(a[r])) ?? 0 }
        c.year = n(0..<4); c.month = n(4..<6); c.day = n(6..<8)
        c.hour = n(8..<10); c.minute = n(10..<12); c.second = n(12..<14)
        c.timeZone = TimeZone(identifier: "UTC")
        return utcCalendar.date(from: c)
    }

    static let utcCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal
    }()

    static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    /// A LIST line in Unix or Windows format; nil for "total 12" and lines it can't read.
    public static func parseList(_ line: String, now: Date = Date()) -> RemoteEntry? {
        let l = line.trimmingCharacters(in: CharacterSet(charactersIn: "\r\n"))
        if l.isEmpty || l.lowercased().hasPrefix("total ") { return nil }
        if let first = l.first, first.isNumber { return parseDos(l) }
        return parseUnix(l, now: now)
    }

    /// "drwxr-xr-x   2 user  group     4096 Jan 15 10:30 name" (year instead of time when old,
    /// group sometimes missing); links end with " -> target".
    static func parseUnix(_ line: String, now: Date) -> RemoteEntry? {
        guard let typeChar = line.first, "-dlbcps".contains(typeChar) else { return nil }
        // Tokens with their positions, so the name keeps its own spaces.
        var tokens: [(text: Substring, end: String.Index)] = []
        var i = line.startIndex
        while i < line.endIndex && tokens.count < 12 {
            while i < line.endIndex && line[i] == " " { i = line.index(after: i) }
            guard i < line.endIndex else { break }
            let start = i
            while i < line.endIndex && line[i] != " " { i = line.index(after: i) }
            tokens.append((line[start..<i], i))
        }
        // Find "Mon DD HH:MM|YYYY".
        var m: Int?
        for k in 3..<max(3, tokens.count - 2) where months.contains(tokens[k].text.prefix(3).lowercased()) {
            if Int(tokens[k + 1].text) != nil && (tokens[k + 2].text.contains(":") || Int(tokens[k + 2].text) != nil) {
                m = k
                break
            }
        }
        guard let mi = m, mi + 2 < tokens.count else { return nil }
        var nameStart = tokens[mi + 2].end
        if nameStart < line.endIndex { nameStart = line.index(after: nameStart) }
        guard nameStart < line.endIndex else { return nil }
        var name = String(line[nameStart...])
        let kind: RemoteKind = typeChar == "d" ? .dir : typeChar == "l" ? .link : .file
        if kind == .link, let r = name.range(of: " -> ") { name = String(name[..<r.lowerBound]) }
        if name == "." || name == ".." { return nil }
        let size = Int64(tokens[mi - 1].text) ?? 0
        let owner = mi >= 4 ? String(tokens[2].text) : nil
        let permsText = String(tokens[0].text.prefix(10))
        let perms = permsText.count == 10 ? permsText : nil
        let date = unixDate(month: String(tokens[mi].text), day: String(tokens[mi + 1].text), timeOrYear: String(tokens[mi + 2].text), now: now)
        return RemoteEntry(name: name, kind: kind, size: size, mtime: date, perms: perms, owner: owner)
    }

    static func unixDate(month: String, day: String, timeOrYear: String, now: Date) -> Date? {
        guard let mon = months.firstIndex(of: month.prefix(3).lowercased()), let d = Int(day) else { return nil }
        var c = DateComponents()
        c.month = mon + 1
        c.day = d
        let cal = utcCalendar
        if timeOrYear.contains(":") {
            let hm = timeOrYear.split(separator: ":")
            c.hour = Int(hm.first ?? "0")
            c.minute = hm.count > 1 ? Int(hm[1]) : 0
            c.year = cal.component(.year, from: now)
            // Without a year, ls means "within the last six months": a future date is last year's.
            if let dt = cal.date(from: c), dt.timeIntervalSince(now) > 86400 { c.year = c.year! - 1 }
        } else {
            c.year = Int(timeOrYear)
        }
        return cal.date(from: c)
    }

    /// "01-15-24  10:30AM       <DIR>          folder" / "01-15-2024  10:30PM   1234 file.txt".
    static func parseDos(_ line: String) -> RemoteEntry? {
        let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
        guard parts.count == 4 else { return nil }
        let dateP = parts[0].split(whereSeparator: { $0 == "-" || $0 == "/" || $0 == "." })
        guard dateP.count == 3, var y = Int(dateP[2]), let mo = Int(dateP[0]), let d = Int(dateP[1]) else { return nil }
        if y < 100 { y += y < 70 ? 2000 : 1900 }
        let t = parts[1].uppercased()
        let pm = t.hasSuffix("PM")
        let am = t.hasSuffix("AM")
        let hm = t.replacingOccurrences(of: "AM", with: "").replacingOccurrences(of: "PM", with: "").split(separator: ":")
        var hour = Int(hm.first ?? "0") ?? 0
        if pm && hour < 12 { hour += 12 }
        if am && hour == 12 { hour = 0 }
        var c = DateComponents()
        c.year = y; c.month = mo; c.day = d; c.hour = hour; c.minute = hm.count > 1 ? Int(hm[1]) : 0
        let isDir = parts[2].uppercased() == "<DIR>"
        let name = parts[3].trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name != ".", name != ".." else { return nil }
        let size = isDir ? 0 : Int64(parts[2].replacingOccurrences(of: ",", with: "")) ?? 0
        return RemoteEntry(name: name, kind: isDir ? .dir : .file, size: size, mtime: utcCalendar.date(from: c))
    }
}
