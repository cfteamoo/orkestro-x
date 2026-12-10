import Foundation

/// A .rdp file for another RDP program ("Connect With" in the tree's menu): the address and the
/// port, nothing else — no user name and no password.
public enum RdpFile {
    /// The file's text. An IPv6 address goes in brackets, as the format wants it before a port.
    public static func text(host: String, port: Int) -> String {
        let h = host.trimmingCharacters(in: .whitespaces)
        let address = h.contains(":") && !h.hasPrefix("[") ? "[\(h)]" : h
        return "full address:s:\(address):\(port)\r\n"
    }

    /// A file name from the connection's name (the other program shows it as the title).
    public static func fileName(for name: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        var s = String(name.unicodeScalars.map { bad.contains($0) ? "-" : Character($0) })
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if s.count > 80 { s = String(s.prefix(80)).trimmingCharacters(in: .whitespaces) }
        return (s.isEmpty ? "connection" : s) + ".rdp"
    }
}
