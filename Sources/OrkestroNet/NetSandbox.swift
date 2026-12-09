import CSandbox
import Foundation
import OrkestroCore

#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// The network helper's sandbox (macOS): before it talks to a server the helper shuts itself
/// in. It cannot read the user's files (the app reads and writes them and hands over the
/// bytes), the app's connections and key, write anywhere or start programs; the network is
/// limited to what its connection needs. The same scheme as the RDP helper's (box.c).
public enum NetSandbox {
    /// A path as a quoted string of the profile language.
    static func quoted(_ path: String) -> String {
        "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func subpaths(_ paths: [String]) -> String {
        paths.filter { $0.hasPrefix("/") }.map { " (subpath \(quoted($0)))" }.joined()
    }

    /// The rules. `hidden`: folders closed wherever they lie; `readable`: folders open even
    /// inside a closed one (the helper's own program and libraries); `home`, `temp`: the user's
    /// home and temporary folders; `port`: the server's port; `anyPort`: FTP, whose data
    /// connections go to ports the server picks. Paths must be real ones (links resolved).
    public static func profile(hidden: [String], readable: [String], home: String?, temp: String?, port: Int, anyPort: Bool) -> String {
        var t = "(version 1)\n(allow default)\n"
        // Writing: nowhere. Downloads are written by the app.
        t += "(deny file-write*)\n(allow file-write* (literal \"/dev/null\") (literal \"/dev/dtracehelper\"))\n"
        // Reading: nothing of the user's. The home folders (the user's and everyone else's),
        // other disks and network folders, the temporary folders and the system keychains.
        t += "(deny file-read*" + subpaths(hidden + [home, temp].compactMap { $0 })
        t += " (subpath \"/Users\") (subpath \"/Volumes\") (subpath \"/Network\") (subpath \"/net\")"
        t += " (subpath \"/private/tmp\") (subpath \"/private/var/tmp\") (subpath \"/Library/Keychains\")"
        t += " (subpath \"/private/var/db/sudo\"))\n"
        // Open again: the helper itself and the libraries next to it, and one file system
        // libraries read at start.
        var open = subpaths(readable)
        if let home, home.hasPrefix("/") { open += " (literal \(quoted(home + "/.CFUserTextEncoding")))" }
        if !open.isEmpty { t += "(allow file-read*" + open + ")\n" }
        // Network: out to the server only, over TCP, and to the system's name lookup. No
        // listening, no UDP, no sockets of programs on this Mac (the SSH agent, say). The
        // sandbox can tell ports apart, not addresses.
        let remote = anyPort ? "*:*" : "*:\(min(65535, max(1, port)))"
        t += "(deny network*)\n(allow network-outbound (remote tcp \"\(remote)\")"
        t += " (literal \"/private/var/run/mDNSResponder\"))\n"
        // No other programs, no requests to other apps, no keychain, no clipboard.
        t += "(deny process-exec*)\n(deny process-fork)\n(deny appleevent-send)\n(deny lsopen)\n"
        t += "(deny mach-lookup (global-name \"com.apple.SecurityServer\") (global-name \"com.apple.securityd.xpc\")"
        t += " (global-name \"com.apple.coreservices.launchservicesd\") (global-name \"com.apple.coreservices.appleevents\")"
        t += " (global-name \"com.apple.pasteboard.1\"))\n"
        return t
    }

    /// The path with links resolved (the sandbox compares real paths: /var is /private/var).
    /// A folder that does not exist keeps its name under its resolved parent.
    static func realPath(_ path: String) -> String {
        if let r = realpath(path, nil) {
            defer { free(r) }
            return String(cString: r)
        }
        let url = URL(fileURLWithPath: path)
        let parent = url.deletingLastPathComponent().path
        if parent != path, let r = realpath(parent, nil) {
            defer { free(r) }
            let p = String(cString: r)
            return (p == "/" ? "" : p) + "/" + url.lastPathComponent
        }
        return path
    }

    /// The folders of the running program that stay readable: its own folder and, inside an
    /// app, the whole Contents folder (the libraries are in Contents/Frameworks).
    static func ownFolders(executable: String) -> [String] {
        let dir = URL(fileURLWithPath: realPath(executable)).deletingLastPathComponent()
        if dir.lastPathComponent == "Helpers" { return [dir.deletingLastPathComponent().path] }
        return [dir.path]
    }

    public static var isAvailable: Bool { orx_sandbox_available() == 1 }

    /// Shut this process in. nil: done (or there is no such sandbox on this system);
    /// otherwise the reason. `hidden`: the folders the app names (its connections and key).
    public static func apply(hidden: [String], kind: NetStart.Kind, port: Int) -> String? {
        guard isAvailable else { return nil }
        var home: String?
        if let h = ProcessInfo.processInfo.environment["HOME"], h.hasPrefix("/") { home = realPath(h) }
        let temp = realPath(NSTemporaryDirectory())
        let exe = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let text = profile(hidden: hidden.map { realPath($0) }, readable: ownFolders(executable: exe), home: home,
                           temp: temp.count > 1 ? temp : nil, port: port, anyPort: kind == .ftp)
        var err = [CChar](repeating: 0, count: 512)
        if orx_sandbox_apply(text, &err, UInt(err.count)) != 0 { return String(cString: err) }
        return nil
    }

    // MARK: the build's check

    private static func canOpen(_ path: String, _ mode: String) -> Bool {
        guard let f = fopen(path, mode) else { return false }
        fclose(f)
        return true
    }

    /// (the name resolved, a TCP connection was made)
    private static func reach(_ host: String, _ port: String) -> (Bool, Bool) {
        var hints = addrinfo()
        hints.ai_socktype = sockStream
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, port, &hints, &res) == 0, let first = res else { return (false, false) }
        defer { freeaddrinfo(first) }
        var next: UnsafeMutablePointer<addrinfo>? = first
        while let a = next {
            let s = socket(a.pointee.ai_family, sockStream, 0)
            if s >= 0 {
                let rc = connect(s, a.pointee.ai_addr, a.pointee.ai_addrlen)
                _ = close(s)
                if rc == 0 { return (true, true) }
            }
            next = a.pointee.ai_next
        }
        return (true, false)
    }

    private static func canListen() -> Bool {
        let s = socket(AF_INET, sockStream, 0)
        guard s >= 0 else { return false }
        defer { _ = close(s) }
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_addr.s_addr = UInt32(0x7f00_0001).bigEndian
        let bound = withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        return bound == 0 && listen(s, 1) == 0
    }

    private static func canStartAProgram() -> Bool {
        var pid = pid_t()
        let name = strdup("/usr/bin/true")
        defer { free(name) }
        let args: [UnsafeMutablePointer<CChar>?] = [name, nil]
        return posix_spawn(&pid, "/usr/bin/true", nil, nil, args, nil) == 0
    }

    /// What the helper must and must not be able to do once shut in; run by the build on the
    /// Mac with the helper just built (`--boxtest`). `hiddenFile`: a file in a folder passed as
    /// hidden; `outsideFile`: a file that must not get written; `homeFile`: a file in the home
    /// folder. Returns the number of failed checks.
    public static func selfTest(kind: NetStart.Kind, hiddenFile: String, outsideFile: String, homeFile: String) -> Int32 {
        var bad: Int32 = 0
        func check(_ what: String, _ ok: Bool) {
            FileHandle.standardError.write(Data("box selftest (\(kind.rawValue)): \(what): \(ok ? "ok" : "FAILED")\n".utf8))
            if !ok { bad += 1 }
        }
        guard isAvailable else {
            check("this system has the sandbox", false)
            return bad
        }
        let home = ProcessInfo.processInfo.environment["HOME"] ?? ""
        let exe = Bundle.main.executablePath ?? CommandLine.arguments[0]
        check("the hidden file is readable before the sandbox", canOpen(hiddenFile, "r"))
        check("a file in the home folder is readable before the sandbox", canOpen(homeFile, "r"))
        let hiddenDir = URL(fileURLWithPath: hiddenFile).deletingLastPathComponent().path
        if let why = apply(hidden: [hiddenDir], kind: kind, port: 443) {
            check("the sandbox is applied (\(why))", false)
            return bad
        }
        check("a hidden folder cannot be read", !canOpen(hiddenFile, "r"))
        check("~/Library cannot be read", !canOpen(home + "/Library/Preferences/.GlobalPreferences.plist", "r"))
        check("~/.ssh cannot be listed", access(home + "/.ssh", R_OK) != 0)
        check("a file in the home folder cannot be read", !canOpen(homeFile, "r"))
        check("a system file can be read", canOpen("/etc/hosts", "r"))
        check("the helper itself can be read", canOpen(exe, "r"))
        check("nothing can be written", !canOpen(outsideFile, "w"))
        check("nothing can be written into the temporary folder",
              !canOpen(NSTemporaryDirectory() + "orkestro-x-box-\(getpid())", "w"))
        check("no other program can be started", !canStartAProgram())
        let (resolved, connected) = reach("example.com", "443")
        check("server names still resolve", resolved)
        check("the server's port can be reached", connected)
        let other = reach("example.com", "80").1
        if kind == .ftp {
            // FTP's data connections go to ports the server picks.
            check("another port can be reached (FTP data connections)", other)
        } else {
            check("another port cannot be reached", !other)
        }
        check("nothing can listen for connections", !canListen())
        // What the helper works with still starts inside: the SSH and FTP libraries, JSON.
        _ = SshConnection(label: "boxtest")
        _ = CurlConn()
        check("messages can be written and read",
              NetMessage.decode(NetRequest.self, NetMessage.json(NetMessage.request, NetRequest(id: 1, op: .home)).dropFirst(5)) != nil)
        return bad
    }
}
