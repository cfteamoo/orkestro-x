import Foundation

/// .orkestro-share files: connections for another Orkestro (or Orkestro X), encrypted with a
/// password. Same format as Orkestro's src/main/share.ts:
///
///   { app: "orkestro-share", version: 1, kdf: { Argon2id params + salt }, data: { iv, ct, tag } }
///
/// data is AES-256-GCM over JSON { entries: [...] }, with the key derived from the password by
/// Argon2id — the vault's own primitives. A wrong password fails the GCM check.
public enum Share {
    public static let fileExtension = "orkestro-share"

    public enum ShareError: Error, Equatable {
        case wrongPassword
        case notShareFile
    }

    /// Fields that are not "extra" settings.
    static let baseKeys: Set<String> = ["id", "kind", "name", "parentId", "order", "host", "port", "username", "domain",
                                        "password", "collapsed"]

    /// Entries for the whole tree (folderIds nil) or for these folders and the connections in them.
    /// A folder whose parent is not exported starts at the top. Passwords in plain text.
    public static func entries(_ nodes: [Node], folderIds: Set<String>?, decrypt: (Secret) throws -> String) rethrows -> [JSONValue] {
        let picked = nodes.filter { n in
            guard let sel = folderIds else { return true }
            return n.isFolder ? sel.contains(n.id) : (n.parentId.map { sel.contains($0) } ?? false)
        }
        func pathOf(_ n: Node) -> [String] {
            var chain = Array(Tree.ancestry(nodes, of: n.id).dropLast())
            if let sel = folderIds {
                var start = chain.count
                while start > 0 && sel.contains(chain[start - 1].id) { start -= 1 }
                chain = Array(chain.suffix(from: start))
            }
            return chain.map(\.name)
        }
        func depth(_ n: Node) -> Int { Tree.ancestry(nodes, of: n.id).count }
        let sorted = picked.sorted {
            let a = $0.isFolder ? 0 : 1, b = $1.isFolder ? 0 : 1
            return a != b ? a < b : depth($0) < depth($1)
        }
        var out: [JSONValue] = []
        for n in sorted {
            var extra: [String: JSONValue] = [:]
            for (k, v) in n.raw where !baseKeys.contains(k) && !v.isNull { extra[k] = v }
            var e: [String: JSONValue] = [
                "kind": .string(n.kind.rawValue), "path": .array(pathOf(n).map { .string($0) }),
                "name": .string(n.name), "extra": .object(extra)
            ]
            if !n.isFolder {
                e["host"] = .string(n.host)
                e["port"] = .number(Double(n.port))
                e["username"] = .string(n.username)
                if n.kind == .rdp { e["domain"] = .string(n.domain) }
                if let s = n.password { e["password"] = .string(try decrypt(s)) }
            }
            out.append(.object(e))
        }
        return out
    }

    public static func encode(_ entries: [JSONValue], password: String) throws -> String {
        let kdf = VaultCrypto.KdfParams.new()
        let key = try VaultCrypto.deriveKey(password: password, params: kdf)
        let body = JSONValue.object(["entries": .array(entries)]).serialized(pretty: false)
        let file = JSONValue.object([
            "app": "orkestro-share", "version": 1, "kdf": kdf.json, "data": try VaultCrypto.encrypt(body, key: key).json
        ])
        return file.serialized(pretty: true)
    }

    /// Whether the text is an .orkestro-share file (checked before asking for its password).
    public static func isShareFile(_ text: String) -> Bool {
        guard let o = (try? JSONValue.parse(text))?.objectValue else { return false }
        return o["app"]?.stringValue == "orkestro-share" && o["kdf"] != nil && o["data"] != nil
    }

    public static func decode(_ text: String, password: String) throws -> ImportFile {
        guard let o = (try? JSONValue.parse(text))?.objectValue, o["app"]?.stringValue == "orkestro-share",
              o["version"]?.intValue == 1, let kdf = VaultCrypto.KdfParams(json: o["kdf"]), let data = Secret(json: o["data"])
        else { throw ShareError.notShareFile }
        let key = try VaultCrypto.deriveKey(password: password, params: kdf)
        let json: String
        do {
            json = try VaultCrypto.decrypt(data, key: key)
        } catch {
            throw ShareError.wrongPassword
        }
        let list = (try? JSONValue.parse(json))?["entries"]?.arrayValue ?? []
        return ImportFile(entries: list.compactMap(entry), skipped: [])
    }

    /// One share entry → an import record (the same path as .rdm: folders merge, connections update).
    static func entry(_ v: JSONValue) -> ImportedEntry? {
        guard let o = v.objectValue, let kind = NodeKind(rawValue: o["kind"]?.stringValue ?? "") else { return nil }
        let extra = o["extra"]?.objectValue ?? [:]
        return ImportedEntry(
            kind: kind,
            parentPath: (o["path"]?.arrayValue ?? []).compactMap(\.stringValue),
            name: o["name"]?.stringValue ?? "",
            host: o["host"]?.stringValue,
            port: o["port"]?.intValue,
            username: o["username"]?.stringValue,
            domain: o["domain"]?.stringValue,
            safePassword: nil,
            raw: extra["foreign"]?.objectValue?["rdm"]?.objectValue ?? [:],
            plainPassword: o["password"]?.stringValue,
            extra: extra)
    }
}
