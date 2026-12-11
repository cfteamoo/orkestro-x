import Foundation

/// The password a connections file has until its user sets one of their own: made by the app,
/// another one for every file (the owner's plan of 11.12; up to 0.68 it was one word everybody
/// knew). It is an ordinary password of the file. Its key is kept on this Mac (master.key), so
/// it is never asked for here, and the password itself lies as a text file among the backups,
/// so that losing this Mac's folder loses nothing.
public enum DefaultPassword {
    /// Lower-case letters and digits without the look-alikes 0 o 1 i l: 31 signs.
    static let alphabet = Array("abcdefghjkmnpqrstuvwxyz23456789")
    static let groups = 4
    static let groupLength = 5

    /// "k7m2p-x3vrt-q9wfh-c4nde": 20 signs, about 99 bits.
    public static func generate() -> String {
        var rng = SystemRandomNumberGenerator()
        return (0..<groups).map { _ in
            String((0..<groupLength).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &rng)] })
        }.joined(separator: "-")
    }

    /// Has `text` the shape of a password made by generate()? A password of that shape typed
    /// into the password window is taken for a default one (a file brought from another
    /// computer, its password read from the text file there).
    public static func looksGenerated(_ text: String) -> Bool {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == groups else { return false }
        return parts.allSatisfy { $0.count == groupLength && $0.allSatisfy { alphabet.contains($0) } }
    }

    static let filePrefix = "Connections-password-"
    static let fileSuffix = ".txt"

    /// "Connections-password-<computer>.txt", the same on the Mac and on Windows. The
    /// computer's name keeps two computers that back up into one folder from overwriting each
    /// other's file.
    public static func fileName(computer: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        var name = String(computer.unicodeScalars.map { bad.contains($0) ? "_" : Character($0) })
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if name.count > 60 { name = String(name.prefix(60)).trimmingCharacters(in: .whitespaces) }
        if name.isEmpty { name = "computer" }
        return filePrefix + name + fileSuffix
    }

    static func isFileName(_ name: String) -> Bool {
        name.hasPrefix(filePrefix) && name.hasSuffix(fileSuffix) && name.count > filePrefix.count + fileSuffix.count
    }

    /// The password in a file: all of it, without the white space around (the file may have
    /// been edited by hand). nil: no file, an empty one, or something that is no password.
    static func read(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url), data.count <= 1024, let text = String(data: data, encoding: .utf8) else { return nil }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
