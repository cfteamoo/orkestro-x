import Crypto
import Foundation

// Remote Desktop Manager (.rdm) import and export, and the shared import path for
// .orkestro-share files. Same behaviour as Orkestro's src/shared/rdm and src/main/rdm.
//
// File structure (from a real RDM 2026.x export):
//   RDMExport > Connections > Connection[]
//   Connection.ConnectionType: 'Group' (folder) | 'RDPConfigured' (RDP) | 'SSHShell' (SSH)
//   Connection.Group: folder path with '\' (a folder's own path; for a connection, its parent's)
//   RDP:  Url (address, port after ':'), RDP/UserName, RDP/Domain, RDP/SafePassword
//   SSH:  Terminal/Host, Terminal/Port, Terminal/Username, Terminal/SafePassword
//   MetaInformation/PasswordHistory — not imported, not written back.
//
// The rest of a Connection is kept with the node (`foreign.rdm`) so that an export back loses
// nothing — but never RDM's passwords: SafePassword is encrypted with a key that is the same in
// every copy of RDM, so anyone could read it from the connections file. Passwords live only in
// the node's own encrypted `password`.

/// One entry of a file, before it becomes a tree node.
public struct ImportedEntry: Sendable, Equatable {
    public var kind: NodeKind
    /// Folder path above the entry ('\'-separated in RDM); for a folder, its parent's path.
    public var parentPath: [String]
    public var name: String
    public var host: String?
    public var port: Int?
    public var username: String?
    public var domain: String?
    /// RDM's SafePassword, as in the file.
    public var safePassword: String?
    /// The whole RDM Connection (build() keeps it without its passwords, for an export back).
    public var raw: [String: JSONValue]
    /// .orkestro-share: the password in plain text (the file itself is encrypted).
    public var plainPassword: String?
    /// .orkestro-share: every other setting of the folder or connection.
    public var extra: [String: JSONValue]?

    public init(kind: NodeKind, parentPath: [String], name: String, host: String? = nil, port: Int? = nil,
                username: String? = nil, domain: String? = nil, safePassword: String? = nil,
                raw: [String: JSONValue] = [:], plainPassword: String? = nil, extra: [String: JSONValue]? = nil) {
        self.kind = kind
        self.parentPath = parentPath
        self.name = name
        self.host = host
        self.port = port
        self.username = username
        self.domain = domain
        self.safePassword = safePassword
        self.raw = raw
        self.plainPassword = plainPassword
        self.extra = extra
    }
}

public struct ImportFile: Sendable, Equatable {
    public var entries: [ImportedEntry]
    /// Entries of kinds Orkestro doesn't support (shown after the import).
    public var skipped: [(name: String, type: String)]

    public static func == (a: ImportFile, b: ImportFile) -> Bool {
        a.entries == b.entries && a.skipped.map(\.name) == b.skipped.map(\.name)
    }

    public var counts: (rdp: Int, ssh: Int, ftp: Int) {
        (entries.filter { $0.kind == .rdp }.count, entries.filter { $0.kind == .ssh }.count, entries.filter { $0.kind == .ftp }.count)
    }

    /// Folder paths in the file (including folders only implied by connection paths).
    public var folders: [[String]] {
        var seen = Set<String>()
        var out: [[String]] = []
        for e in entries {
            let path = e.kind == .folder ? e.parentPath + [e.name] : e.parentPath
            for i in stride(from: 1, through: path.count, by: 1) {
                let p = Array(path.prefix(i))
                let k = Rdm.key(p)
                if seen.insert(k).inserted { out.append(p) }
            }
        }
        return out
    }

    /// Keep only the checked folders (keys from Rdm.key). A connection is kept when its folder is
    /// checked; paths are cut at the nearest unchecked folder, so a checked folder whose parent is
    /// not checked becomes a top-level folder of the import.
    public func selecting(_ checked: Set<String>) -> ImportFile {
        func cut(_ path: [String]) -> [String] {
            var start = path.count
            while start > 0 && checked.contains(Rdm.key(Array(path.prefix(start)))) { start -= 1 }
            return Array(path.suffix(from: start))
        }
        let kept: [ImportedEntry] = entries.compactMap { e in
            let own = e.kind == .folder ? e.parentPath + [e.name] : e.parentPath
            guard !own.isEmpty, checked.contains(Rdm.key(own)) else { return nil }
            var c = e
            let p = cut(own)
            c.parentPath = e.kind == .folder ? Array(p.dropLast()) : p
            return c
        }
        return ImportFile(entries: kept, skipped: skipped)
    }
}

public struct ImportResult: Sendable {
    /// The whole tree after the import.
    public var nodes: [Node]
    public var folders = 0
    public var rdp = 0
    public var ssh = 0
    public var ftp = 0
    /// Existing connections updated.
    public var updated = 0
    /// Their ids.
    public var updatedIds: [String] = []
    public var passwordsImported = 0
    /// Passwords that could not be decoded.
    public var passwordsFailed = 0
    /// VPNs the file names for new folders and connections that this Mac doesn't have (so they
    /// were left without that VPN), sorted, each once.
    public var missingVpns: [String] = []
}

public enum Rdm {
    /// Folder path as one string (for checked sets).
    public static func key(_ path: [String]) -> String { path.joined(separator: "\u{0}") }

    // MARK: SafePassword (RDM's built-in key)

    public enum PasswordKind: Sendable { case rdp, ssh }

    /// RDM's built-in key material per entry type (RDP block, Terminal block for SSH): the MD5 of
    /// a GUID that is the same in every copy of RDM, extended from 16 to 24 bytes.
    static func key(_ kind: PasswordKind) -> [UInt8] {
        let guid = kind == .rdp ? "{9E6D0FD3-AD2B-4fe1-BBAC-F520BF2F1AE1}" : "{D6037472-976A-4EAB-8135-DE779F4EDF29}"
        let h = Array(Insecure.MD5.hash(data: Data(guid.utf8)))
        return h + h.prefix(8)
    }

    /// SafePassword (base64) → plain text, or nil if it isn't a valid built-in-key password.
    public static func decodePassword(_ safe: String, kind: PasswordKind) -> String? {
        guard let data = Data(base64Encoded: safe.trimmingCharacters(in: .whitespacesAndNewlines)),
              !data.isEmpty, data.count % 8 == 0
        else { return nil }
        let plain = TripleDES.ecb(Array(data), key: key(kind), encrypt: false)
        guard let pad = plain.last, pad >= 1, pad <= 8, Int(pad) <= plain.count else { return nil }
        guard plain.suffix(Int(pad)).allSatisfy({ $0 == pad }) else { return nil }
        return String(bytes: plain.dropLast(Int(pad)), encoding: .utf8)
    }

    /// Plain text → SafePassword that RDM reads without a file password.
    public static func encodePassword(_ plain: String, kind: PasswordKind) -> String {
        var data = Array(plain.utf8)
        let pad = 8 - data.count % 8
        data += [UInt8](repeating: UInt8(pad), count: pad)
        return Data(TripleDES.ecb(data, key: key(kind), encrypt: true)).base64EncodedString()
    }

    /// An .rdm exported with a file password: base64 of a Devolutions Crypto container (0D 0C …).
    public static func isProtected(_ text: String) -> Bool {
        let t = text.drop { $0.isWhitespace }
        if t.hasPrefix("<") { return false }
        guard let head = Data(base64Encoded: String(t.prefix(16))) else { return false }
        return head.count >= 2 && head[head.startIndex] == 0x0D && head[head.startIndex + 1] == 0x0C
    }

    // MARK: parse

    public static func parse(_ xml: String) throws -> ImportFile {
        let doc = try XmlTree.parse(xml, arrays: ["Connection"])
        let root = doc["RDMExport"]?.objectValue ?? doc["Connections"]?.objectValue ?? [:]
        let conns = root["Connections"]?.objectValue ?? root
        let list = conns["Connection"]?.arrayValue ?? []
        var entries: [ImportedEntry] = []
        var skipped: [(name: String, type: String)] = []
        for item in list {
            guard let c = item.objectValue else { continue }
            let type = str(c["ConnectionType"])
            let name = str(c["Name"]) ?? ""
            guard let kind = mapKind(type) else {
                skipped.append((name, type ?? "—"))
                continue
            }
            let group = splitGroup(str(c["Group"]))
            let parent = kind == .folder ? Array(group.dropLast()) : group
            var e = ImportedEntry(kind: kind, parentPath: parent, name: name, raw: c)
            if kind == .rdp {
                let (h, p) = splitHostPort(str(c["Url"]))
                e.host = h
                e.port = p ?? 3389
                let rdp = c["RDP"]?.objectValue ?? [:]
                e.username = str(rdp["UserName"])
                e.domain = str(rdp["Domain"])
                e.safePassword = str(rdp["SafePassword"])
            } else if kind == .ssh {
                let t = c["Terminal"]?.objectValue ?? [:]
                e.host = str(t["Host"])
                e.port = str(t["Port"]).flatMap { Int($0) } ?? 22
                e.username = str(t["Username"])
                e.safePassword = str(t["SafePassword"])
            }
            if e.name.isEmpty { e.name = e.host ?? type ?? "" }
            entries.append(e)
        }
        return ImportFile(entries: entries, skipped: skipped)
    }

    static func str(_ v: JSONValue?) -> String? {
        guard let v else { return nil }
        let s: String
        switch v {
        case .string(let x): s = x
        case .number, .bool: s = XmlTree.text(v)
        default: return nil
        }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /// RDM '\' path → segments; empty ones are dropped.
    static func splitGroup(_ g: String?) -> [String] {
        (g ?? "").split(separator: "\\").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// RDM doesn't use bracketed IPv6: split at the last ':' when a number follows.
    static func splitHostPort(_ url: String?) -> (String?, Int?) {
        guard let s = url, !s.isEmpty else { return (nil, nil) }
        if let i = s.lastIndex(of: ":") {
            let tail = s[s.index(after: i)...]
            if (1...5).contains(tail.count), tail.allSatisfy(\.isNumber), let p = Int(tail) {
                return (String(s[..<i]), p)
            }
        }
        return (s, nil)
    }

    static func mapKind(_ t: String?) -> NodeKind? {
        switch t {
        case "Group": return .folder
        case "RDPConfigured", "RDPWindows", "RDP": return .rdp
        case "SSHShell", "SSH": return .ssh
        default: return nil
        }
    }

    // MARK: build (merge into the tree)

    /// Merge a file into the tree under `target` (nil = top level). Importing the same file again
    /// does not duplicate: a folder with the same name in the same place is reused; a connection
    /// of the same kind with the same name and address in the same folder is updated (username,
    /// domain, password, port), everything else of it is kept.
    ///
    /// VPN (the owner's rule, as in the Windows app): an import never changes the VPN of a folder
    /// or connection already in the tree. A new one takes the file's VPN only when `localVpns` (the
    /// VPNs this Mac has) holds one of that name, case ignored, written as this Mac names it;
    /// otherwise it gets none: a folder follows the folder above, a connection "as its folder".
    /// "No VPN" comes over as it is.
    public static func build(_ file: ImportFile, into existing: [Node], target: String?, localVpns: [String],
                             encrypt: (String) throws -> Secret) throws -> ImportResult {
        try build(file, into: existing, target: target, localVpns: localVpns, preview: false, encrypt: encrypt)
    }

    /// What an import would leave out: the file's VPNs for new folders and connections that are
    /// not among `localVpns`. For showing before the import.
    public static func missingVpns(_ file: ImportFile, in existing: [Node], target: String?, localVpns: [String]) -> [String] {
        let noSecret: (String) throws -> Secret = { _ in Secret(ct: "", iv: "", tag: "") }
        let r = try? build(file, into: existing, target: target, localVpns: localVpns, preview: true, encrypt: noSecret)
        return r?.missingVpns ?? []
    }

    /// The existing connections an import would change (same kind, name and address in the same
    /// folder): the username, port, password and settings of each would come from the file.
    /// For showing them before the import.
    public static func updates(_ file: ImportFile, in existing: [Node], target: String?) -> [Node] {
        let noSecret: (String) throws -> Secret = { _ in Secret(ct: "", iv: "", tag: "") }
        guard let r = try? build(file, into: existing, target: target, localVpns: [], preview: true,
                                 encrypt: noSecret) else { return [] }
        let ids = Set(r.updatedIds)
        return existing.filter { ids.contains($0.id) }
    }

    /// `preview`: only find out what would happen (no password is decoded or encrypted).
    static func build(_ file: ImportFile, into existing: [Node], target: String?, localVpns: [String], preview: Bool,
                      encrypt: (String) throws -> Secret) throws -> ImportResult {
        var res = ImportResult(nodes: existing)
        func same(_ a: String, _ b: String) -> Bool {
            a.trimmingCharacters(in: .whitespaces).lowercased() == b.trimmingCharacters(in: .whitespaces).lowercased()
        }
        let existingIds = Set(existing.map(\.id))
        var missing = Set<String>()
        /// The file's VPN as this Mac names it, or nil (and remembered as missing).
        func localVpn(_ name: String) -> String? {
            if let mine = localVpns.first(where: { same($0, name) }) { return mine }
            missing.insert(name.trimmingCharacters(in: .whitespaces))
            return nil
        }
        /// A new folder's or connection's VPN settings from the file, after the rule above.
        func vpnForNew(_ extra: [String: JSONValue], kind: NodeKind) -> [String: JSONValue] {
            var out = extra
            let name = extra["vpn"]?.stringValue.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
            if kind == .folder {
                // A folder's own VPN, or "none" (kept as it is).
                if let name { out["vpn"] = localVpn(name).map { JSONValue.string($0) } }
                return out
            }
            if extra["vpnMode"]?.stringValue == VpnMode.custom.rawValue {
                if let name, let mine = localVpn(name) {
                    out["vpn"] = .string(mine)
                } else {
                    out["vpn"] = nil
                    out["vpnMode"] = .string(VpnMode.folder.rawValue)
                }
            } else {
                // "As its folder" or "no VPN": a leftover name means nothing here.
                out["vpn"] = nil
            }
            return out
        }
        func ensureFolder(_ segments: [String]) -> String? {
            var parent = target
            for name in segments {
                if let f = res.nodes.first(where: { $0.isFolder && $0.parentId == parent && same($0.name, name) }) {
                    parent = f.id
                    continue
                }
                let f = Node(kind: .folder, name: name, parentId: parent, order: Tree.nextOrder(res.nodes, parentId: parent))
                res.nodes.append(f)
                res.folders += 1
                parent = f.id
            }
            return parent
        }
        func password(_ e: ImportedEntry) throws -> Secret? {
            if e.kind == .folder || preview { return nil }
            if let p = e.plainPassword {
                res.passwordsImported += 1
                return try encrypt(p)
            }
            guard let safe = e.safePassword, e.kind == .rdp || e.kind == .ssh else { return nil }
            guard let plain = decodePassword(safe, kind: e.kind == .rdp ? .rdp : .ssh) else {
                res.passwordsFailed += 1
                return nil
            }
            res.passwordsImported += 1
            return try encrypt(plain)
        }

        for e in file.entries {
            // Settings from a shared file: only the known ones, with values of the right kind.
            var extra = Share.cleanExtra(e.extra ?? [:], kind: e.kind)
            // An existing folder or connection keeps its own VPN whatever the file says.
            let fileVpn = extra.filter { $0.key == "vpn" || $0.key == "vpnMode" }
            extra["vpn"] = nil
            extra["vpnMode"] = nil
            if e.kind == .folder {
                let id = ensureFolder(e.parentPath + [e.name])
                if let id, let i = res.nodes.firstIndex(where: { $0.id == id }) {
                    for (k, v) in extra { res.nodes[i].raw[k] = v }
                    if !existingIds.contains(id) {
                        for (k, v) in vpnForNew(fileVpn, kind: .folder) { res.nodes[i].raw[k] = v }
                    }
                }
                continue
            }
            let parent = ensureFolder(e.parentPath)
            let secret = try password(e)
            let host = e.host ?? ""
            if let i = res.nodes.firstIndex(where: {
                $0.kind == e.kind && $0.parentId == parent && same($0.name, e.name) && same($0.host, host)
            }) {
                var n = res.nodes[i]
                for (k, v) in extra { n.raw[k] = v }
                n.username = e.username ?? ""
                if let p = e.port { n.port = p }
                if let secret { n.password = secret }
                if n.kind == .rdp { n.domain = e.domain ?? "" }
                if !e.raw.isEmpty { n.raw["foreign"] = foreign(n.raw["foreign"], rdm: e.raw) }
                res.nodes[i] = n
                res.updated += 1
                res.updatedIds.append(n.id)
                continue
            }
            var n = Node(kind: e.kind, name: e.name, parentId: parent, order: Tree.nextOrder(res.nodes, parentId: parent))
            for (k, v) in extra { n.raw[k] = v }
            for (k, v) in vpnForNew(fileVpn, kind: e.kind) { n.raw[k] = v }
            n.host = host
            n.username = e.username ?? ""
            n.password = secret
            switch e.kind {
            case .rdp:
                n.port = e.port ?? 3389
                n.domain = e.domain ?? ""
                res.rdp += 1
            case .ftp:
                n.port = e.port ?? n.encryption.defaultPort
                res.ftp += 1
            default:
                n.port = e.port ?? 22
                res.ssh += 1
            }
            if !e.raw.isEmpty { n.raw["foreign"] = foreign(n.raw["foreign"], rdm: e.raw) }
            res.nodes.append(n)
        }
        res.missingVpns = missing.sorted { $0.lowercased() < $1.lowercased() }
        return res
    }

    static func foreign(_ old: JSONValue?, rdm: [String: JSONValue]) -> JSONValue {
        var f = old?.objectValue ?? [:]
        f["rdm"] = .object(scrubbed(rdm))
        return .object(f)
    }

    // MARK: no RDM passwords in the connections file

    /// An RDM Connection as it may be kept in the connections file: without MetaInformation
    /// (password history) and without any field that holds a password, passphrase or private key
    /// (SafePassword and its relatives, at any depth). On/off settings with such a name stay.
    static func scrubbed(_ rdm: [String: JSONValue]) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        for (k, v) in rdm {
            if k == "MetaInformation" { continue }
            let name = k.lowercased()
            if name.contains("password") || name.contains("passphrase") || name.contains("privatekey") {
                guard isFlag(v) else { continue }
            }
            out[k] = scrubbedValue(v)
        }
        return out
    }

    private static func scrubbedValue(_ v: JSONValue) -> JSONValue {
        switch v {
        case .object(let o): return .object(scrubbed(o))
        case .array(let a): return .array(a.map { scrubbedValue($0) })
        default: return v
        }
    }

    /// true / false, as RDM writes its switches ("AllowPasswordSaving": "true").
    private static func isFlag(_ v: JSONValue) -> Bool {
        switch v {
        case .bool: return true
        case .string(let s): return ["true", "false"].contains(s.lowercased())
        default: return false
        }
    }

    /// Remove RDM's passwords from nodes imported before 0.41 (they were kept in `foreign.rdm`).
    /// Returns whether anything changed.
    @discardableResult
    public static func scrubForeign(_ nodes: inout [Node]) -> Bool {
        var changed = false
        for i in nodes.indices {
            guard var f = nodes[i].raw["foreign"]?.objectValue, let rdm = f["rdm"]?.objectValue else { continue }
            let clean = scrubbed(rdm)
            if clean != rdm {
                f["rdm"] = .object(clean)
                nodes[i].raw["foreign"] = .object(f)
                changed = true
            }
        }
        return changed
    }

    /// The same for a connections file as text (a backup): the new text, or nil when the file
    /// had nothing to remove or can't be read. Nothing else in the file is touched.
    public static func scrubFile(_ data: Data) -> Data? {
        guard var obj = (try? JSONValue.parse(data))?.objectValue, obj["app"]?.stringValue == "orkestro",
              let list = obj["nodes"]?.arrayValue
        else { return nil }
        var changed = false
        let cleaned: [JSONValue] = list.map { item in
            guard var node = item.objectValue, var f = node["foreign"]?.objectValue, let rdm = f["rdm"]?.objectValue else { return item }
            let clean = scrubbed(rdm)
            if clean == rdm { return item }
            f["rdm"] = .object(clean)
            node["foreign"] = .object(f)
            changed = true
            return .object(node)
        }
        guard changed else { return nil }
        obj["nodes"] = .array(cleaned)
        return JSONValue.object(obj).data(pretty: true)
    }

    // MARK: export

    /// The tree (or these folders with the connections directly in them) as a file RDM opens
    /// without a password. FTP connections are left out: RDM has its own FTP format.
    /// Passwords go in RDM's own form, which anyone with the file can read — or not at all
    /// (`passwords: false`). Returns the XML and how many passwords were written.
    public static func export(_ nodes: [Node], folders: Set<String>?, passwords: Bool = true,
                              decrypt: (Secret) throws -> String,
                              databaseId: String = UUID().uuidString.lowercased()) rethrows -> (xml: String, passwords: Int) {
        var written = 0
        var list: [JSONValue] = []
        for n in ordered(nodes) where n.kind != .ftp {
            if let sel = folders {
                if n.isFolder ? !sel.contains(n.id) : !(n.parentId.map(sel.contains) ?? false) { continue }
            }
            var c = scrubbed(n.raw["foreign"]?.objectValue?["rdm"]?.objectValue ?? [:])
            c["Name"] = .string(n.name)
            c["Group"] = .string(groupPath(nodes, n, included: folders))
            switch n.kind {
            case .folder:
                c["ConnectionType"] = .string("Group")
                c["RDP"] = nil
                c["Terminal"] = nil
                c["Url"] = nil
            case .rdp:
                if c["ConnectionType"] == nil { c["ConnectionType"] = .string("RDPConfigured") }
                c["Url"] = .string(n.port != 3389 ? "\(n.host):\(n.port)" : n.host)
                var rdp = c["RDP"]?.objectValue ?? [:]
                rdp["UserName"] = .string(n.username)
                rdp["Domain"] = n.domain.isEmpty ? nil : .string(n.domain)
                if passwords, let s = n.password {
                    rdp["SafePassword"] = .string(encodePassword(try decrypt(s), kind: .rdp))
                    written += 1
                } else {
                    rdp["SafePassword"] = nil
                }
                c["RDP"] = .object(rdp)
            case .ssh:
                if c["ConnectionType"] == nil { c["ConnectionType"] = .string("SSHShell") }
                var t = c["Terminal"]?.objectValue ?? [:]
                t["Host"] = .string(n.host)
                t["Port"] = n.port != 22 ? .string(String(n.port)) : nil
                t["Username"] = .string(n.username)
                if passwords, let s = n.password {
                    t["SafePassword"] = .string(encodePassword(try decrypt(s), kind: .ssh))
                    written += 1
                } else {
                    t["SafePassword"] = nil
                }
                c["Terminal"] = .object(t)
            case .ftp:
                continue
            }
            list.append(.object(c))
        }
        // RDM's own order at the top: Connections, DatabaseID, Version.
        var out = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<RDMExport>\n"
        if list.isEmpty {
            out += "  <Connections></Connections>\n"
        } else {
            XmlTree.element("Connections", .object(["Connection": .array(list)]), indent: 1, into: &out)
        }
        XmlTree.element("DatabaseID", .string(databaseId), indent: 1, into: &out)
        XmlTree.element("Version", .string("2"), indent: 1, into: &out)
        out += "</RDMExport>\n"
        return (out, written)
    }

    /// FTP/SFTP connections an export of the tree (or of these folders) leaves out.
    public static func exportSkipped(_ nodes: [Node], folders: Set<String>?) -> Int {
        nodes.filter { n in
            guard n.kind == .ftp else { return false }
            guard let sel = folders else { return true }
            return n.parentId.map(sel.contains) ?? false
        }.count
    }

    /// For a connection: the parent folders' path; for a folder: including itself. Exporting part
    /// of the tree, the path starts at the nearest folder that is not exported.
    static func groupPath(_ nodes: [Node], _ n: Node, included: Set<String>?) -> String {
        let chain = Tree.ancestry(nodes, of: n.id)
        var folders = n.isFolder ? chain : Array(chain.dropLast())
        if let inc = included {
            var start = folders.count
            while start > 0 && inc.contains(folders[start - 1].id) { start -= 1 }
            folders = Array(folders.suffix(from: start))
        }
        return folders.map(\.name).joined(separator: "\\")
    }

    /// Folders before their contents, A–Z, so RDM sees folders first.
    static func ordered(_ nodes: [Node]) -> [Node] {
        var out: [Node] = []
        func walk(_ parent: String?) {
            for n in Tree.children(nodes, of: parent, manual: false) {
                out.append(n)
                if n.isFolder { walk(n.id) }
            }
        }
        walk(nil)
        return out
    }
}
