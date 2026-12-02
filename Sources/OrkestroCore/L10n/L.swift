import Foundation

public enum Lang: String, CaseIterable, Sendable { case en, ru }

/// UI strings in two languages (English default). Every UI string lives in Strings+en.swift and
/// Strings+ru.swift under the same key; a missing Russian string falls back to English.
public enum L {
    nonisolated(unsafe) public static var lang: Lang = .en

    public static func t(_ key: String, _ args: CustomStringConvertible...) -> String {
        let table = lang == .ru ? ru : en
        var s = table[key] ?? en[key] ?? key
        for (i, a) in args.enumerated() {
            s = s.replacingOccurrences(of: "{\(i)}", with: a.description)
        }
        return s
    }

    /// Plural form: English one / many; Russian one / few / many.
    public static func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        if lang == .en { return n == 1 ? one : many }
        let m10 = n % 10, m100 = n % 100
        if m10 == 1 && m100 != 11 { return one }
        if (2...4).contains(m10) && !(12...14).contains(m100) { return few }
        return many
    }

    /// "1 file", "2 files" / «1 файл», «2 файла», «5 файлов».
    public static func filesCount(_ n: Int) -> String {
        t(plural(n, "files.count.one", "files.count.few", "files.count.many"), n)
    }

    /// File size: 512 B, 1.5 KB, 3.2 MB… (Russian uses a comma).
    public static func bytes(_ n: Int64) -> String {
        if n < 1024 { return "\(n) \(t("bytes.b"))" }
        var v = Double(n) / 1024
        var unit = 0
        while v >= 1024 && unit < 3 { v /= 1024; unit += 1 }
        var s = v >= 100 ? String(Int(v.rounded())) : String(format: "%.1f", v)
        if s.hasSuffix(".0") { s.removeLast(2) }
        s = s.replacingOccurrences(of: ".", with: t("bytes.decimal"))
        return "\(s) \(t("bytes.units.\(unit)"))"
    }
}
