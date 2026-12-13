import Crypto
import Foundation

/// Which published version to offer as an update. Releases for everyone are X.Y; the builds
/// between them are betas: every 0.N, and X.Y-betaN (the betas of 1.1 come before 1.1).
public enum UpdateCheck {
    public struct Release: Equatable, Sendable {
        public var version: String
        public var page: URL
        public var dmg: URL?
        /// A build between releases: marked "pre-release" on GitHub or named so.
        public var beta: Bool
        /// The macOS it needs (its text says "Requires macOS N"); nil: nothing said.
        public var minMacOS: Int?
        /// The .dmg's SHA-256 as its text gives it (lower-case hex); nil: not given — the app
        /// then only opens the download, it doesn't install (0.90).
        public var sha256: String?

        public init(version: String, page: URL, dmg: URL? = nil, beta: Bool = false, minMacOS: Int? = nil,
                    sha256: String? = nil) {
            self.version = version
            self.page = page
            self.dmg = dmg
            self.beta = beta
            self.minMacOS = minMacOS
            self.sha256 = sha256
        }
    }

    /// "1.1-beta2" → ([1, 1], 2); "0.54" → ([0, 54], nil).
    static func parts(_ version: String) -> (numbers: [Int], beta: Int?) {
        var text = version.trimmingCharacters(in: .whitespaces).lowercased()
        if text.hasPrefix("v") { text.removeFirst() }
        var beta: Int?
        if let r = text.range(of: "-beta") {
            beta = Int(text[r.upperBound...]) ?? 0
            text = String(text[..<r.lowerBound])
        } else if let dash = text.firstIndex(of: "-") {
            // Another suffix: counted as a build before the release.
            beta = 0
            text = String(text[..<dash])
        }
        return (text.split(separator: ".").map { Int($0) ?? 0 }, beta)
    }

    /// -1, 0 or 1. Number by number (0.10 is after 0.9); with equal numbers a beta is before
    /// the release, and beta 2 before beta 10.
    public static func compare(_ a: String, _ b: String) -> Int {
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.numbers.count, y.numbers.count) {
            let p = i < x.numbers.count ? x.numbers[i] : 0, q = i < y.numbers.count ? y.numbers[i] : 0
            if p != q { return p < q ? -1 : 1 }
        }
        let p = x.beta ?? Int.max, q = y.beta ?? Int.max
        return p == q ? 0 : (p < q ? -1 : 1)
    }

    public static func isBetaName(_ version: String) -> Bool { parts(version).beta != nil }

    /// "Requires macOS 27 or later." in a release's text → 27.
    static func requiredMacOS(_ text: String) -> Int? {
        guard let r = text.range(of: "Requires macOS ", options: .caseInsensitive) else { return nil }
        let digits = text[r.upperBound...].prefix { $0.isNumber }
        return Int(digits)
    }

    /// "`<64 hex digits>`  Orkestro-1.0-arm64.dmg" in a release's text (as the release jobs write
    /// it) → the digits in lower case, for that file.
    public static func sha256(in text: String, file: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) where line.contains(file) {
            let runs: [Substring] = String(line).split(whereSeparator: { !$0.isHexDigit })
            if let hex = runs.first(where: { $0.count == 64 }) { return String(hex).lowercased() }
        }
        return nil
    }

    /// A file's SHA-256 as lower-case hex.
    public static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The releases in GitHub's answer (GET /repos/…/releases); drafts are left out.
    public static func releases(_ json: JSONValue) -> [Release] {
        (json.arrayValue ?? []).compactMap { r -> Release? in
            guard r["draft"]?.boolValue != true, let tag = r["tag_name"]?.stringValue,
                let page = r["html_url"]?.stringValue.flatMap(URL.init(string:))
            else { return nil }
            let dmg = (r["assets"]?.arrayValue ?? [])
                .compactMap { $0["browser_download_url"]?.stringValue }
                .first { $0.lowercased().hasSuffix(".dmg") }
                .flatMap(URL.init(string:))
            let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            let body = r["body"]?.stringValue ?? ""
            return Release(version: version, page: page, dmg: dmg,
                           beta: r["prerelease"]?.boolValue == true || isBetaName(version),
                           minMacOS: requiredMacOS(body),
                           sha256: dmg.flatMap { sha256(in: body, file: $0.lastPathComponent) })
        }
    }

    /// The newest version this Mac may be offered: betas only when asked for, and never a
    /// build that needs a newer macOS than this one (`macOS`: its major version).
    public static func newest(_ list: [Release], betas: Bool, macOS: Int) -> Release? {
        list.filter { (betas || !$0.beta) && ($0.minMacOS ?? 0) <= macOS }
            .max { compare($0.version, $1.version) < 0 }
    }
}
