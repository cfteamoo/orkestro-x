import Foundation

/// Folder/connection tree operations. Pure functions over a node array.
public enum Tree {
    /// A folder's name without its bracketed tail: "Acme (AB-3, 11)" → "Acme" (for the tab's
    /// second line). A name that is all brackets stays as it is.
    public static func plainName(_ name: String) -> String {
        guard name.hasSuffix(")"), let open = name.firstIndex(of: "(") else { return name }
        let head = name[..<open].trimmingCharacters(in: .whitespaces)
        return head.isEmpty ? name : head
    }

    /// Names compared like Finder: case-insensitive, numbers by value ("srv2" before "srv10").
    public static func compareNames(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: [.caseInsensitive, .numeric, .diacriticInsensitive]) == .orderedAscending
    }

    public static func children(_ nodes: [Node], of parentId: String?, manual: Bool) -> [Node] {
        sort(nodes.filter { $0.parentId == parentId }, manual: manual)
    }

    /// Siblings in display order: A–Z (folders first) or the manual order.
    public static func sort(_ list: [Node], manual: Bool) -> [Node] {
        if manual {
            return list.sorted { $0.order != $1.order ? $0.order < $1.order : compareNames($0.name, $1.name) }
        }
        return list.sorted {
            $0.kind.rank != $1.kind.rank ? $0.kind.rank < $1.kind.rank : compareNames($0.name, $1.name)
        }
    }

    /// All descendants of a node (not the node itself).
    public static func descendantIds(_ nodes: [Node], of id: String) -> Set<String> {
        var out = Set<String>()
        var stack = [id]
        var byParent: [String: [String]] = [:]
        for n in nodes { if let p = n.parentId { byParent[p, default: []].append(n.id) } }
        while let cur = stack.popLast() {
            for c in byParent[cur] ?? [] where !out.contains(c) {
                out.insert(c)
                stack.append(c)
            }
        }
        return out
    }

    public static func remove(_ nodes: [Node], id: String) -> [Node] {
        var gone = descendantIds(nodes, of: id)
        gone.insert(id)
        return nodes.filter { !gone.contains($0.id) }
    }

    public static func nextOrder(_ nodes: [Node], parentId: String?) -> Int {
        (nodes.filter { $0.parentId == parentId }.map(\.order).max() ?? -1) + 1
    }

    /// Move a node into folder newParentId before beforeId (or to the end). A folder can't move
    /// into itself or its descendants — then the input is returned unchanged.
    public static func move(_ nodes: [Node], id: String, to newParentId: String?, before beforeId: String?) -> [Node] {
        guard let node = nodes.first(where: { $0.id == id }) else { return nodes }
        if newParentId == id { return nodes }
        if let p = newParentId {
            if descendantIds(nodes, of: id).contains(p) { return nodes }
            guard nodes.first(where: { $0.id == p })?.isFolder == true else { return nodes }
        }
        var siblings = nodes.filter { $0.parentId == newParentId && $0.id != id }.sorted { $0.order < $1.order }
        var moved = node
        moved.parentId = newParentId
        let idx = beforeId.flatMap { b in siblings.firstIndex { $0.id == b } } ?? siblings.count
        siblings.insert(moved, at: idx)
        var orderById: [String: Int] = [:]
        for (i, n) in siblings.enumerated() { orderById[n.id] = i }
        return nodes.map { n in
            var n = n
            if n.id == id { n.parentId = newParentId }
            if let o = orderById[n.id] { n.order = o }
            return n
        }
    }

    /// Path from the root to the node (inclusive).
    public static func ancestry(_ nodes: [Node], of id: String) -> [Node] {
        var byId: [String: Node] = [:]
        for n in nodes { byId[n.id] = n }
        var out: [Node] = []
        var seen = Set<String>()
        var cur = byId[id]
        while let c = cur, !seen.contains(c.id) {
            seen.insert(c.id)
            out.insert(c, at: 0)
            cur = c.parentId.flatMap { byId[$0] }
        }
        return out
    }

    /// Open every collapsed folder above the node; nil when nothing had to open.
    public static func expand(_ nodes: [Node], to id: String) -> [Node]? {
        let closed = Set(ancestry(nodes, of: id).filter { $0.id != id && $0.isFolder && $0.collapsed }.map(\.id))
        if closed.isEmpty { return nil }
        return nodes.map { n in
            var n = n
            if closed.contains(n.id) { n.collapsed = false }
            return n
        }
    }

    public enum Source: Equatable, Sendable { case own, folder, global }

    /// Setting inheritance: connection → folders up the tree → global value.
    public static func inherited<T>(_ nodes: [Node], id: String, global: T, get: (Node) -> T?) -> (value: T, source: Source) {
        let chain = ancestry(nodes, of: id).reversed()
        for (i, n) in chain.enumerated() {
            if let v = get(n) { return (v, i == 0 ? .own : .folder) }
        }
        return (global, .global)
    }

    /// The VPN a connection brings up first: its own, none, or the nearest folder's.
    public static func vpn(for node: Node, in nodes: [Node]) -> String? {
        switch node.vpnMode {
        case .none: return nil
        case .custom: return node.vpn
        case .folder: return folderVpn(ancestry(nodes, of: node.id).filter { $0.isFolder })
        }
    }

    /// The VPN a chain of folders (outermost first) gives: the nearest folder that says
    /// something decides, with a VPN or with "no VPN"; a folder with nothing chosen follows
    /// the one above.
    private static func folderVpn(_ chain: [Node]) -> String? {
        for n in chain.reversed() {
            if n.folderWithoutVpn { return nil }
            if let v = n.vpn { return v }
        }
        return nil
    }

    /// What a folder gets from the folders above it when nothing is chosen on it.
    public static func vpnAbove(_ folder: Node, in nodes: [Node]) -> String? {
        folderVpn(ancestry(nodes, of: folder.id).filter { $0.isFolder && $0.id != folder.id })
    }

    /// VPNs chosen anywhere in the tree (company VPNs): folders and connections with their own.
    public static func companyVpns(_ nodes: [Node]) -> Set<String> {
        var out = Set<String>()
        for n in nodes {
            if n.isFolder, let v = n.vpn { out.insert(v) }
            if !n.isFolder, n.vpnMode == .custom, let v = n.vpn { out.insert(v) }
        }
        return out
    }

    public static func search(_ nodes: [Node], _ query: String) -> [Node] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return [] }
        return nodes.filter { n in
            if n.isFolder { return n.name.lowercased().contains(q) }
            return n.name.lowercased().contains(q) || n.host.lowercased().contains(q)
                || n.username.lowercased().contains(q)
        }
    }

    /// Visible rows of the tree in display order with their depth (collapsed folders hide children).
    public static func flatten(_ nodes: [Node], manual: Bool) -> [(node: Node, depth: Int)] {
        var byParent: [String?: [Node]] = [:]
        for n in nodes { byParent[n.parentId, default: []].append(n) }
        let ids = Set(nodes.map(\.id))
        // Orphans (parent missing) are shown at the top level.
        let roots = nodes.filter { $0.parentId == nil || !ids.contains($0.parentId!) }
        var out: [(Node, Int)] = []
        var seen = Set<String>()
        func walk(_ list: [Node], _ depth: Int) {
            for n in sort(list, manual: manual) where !seen.contains(n.id) {
                seen.insert(n.id)
                out.append((n, depth))
                if n.isFolder && !n.collapsed { walk(byParent[n.id] ?? [], depth + 1) }
            }
        }
        walk(roots, 0)
        return out
    }
}

/// How many connections the tree has, by type. Folders don't count; SFTP is apart from FTP.
public struct ConnectionStats: Equatable, Sendable {
    public var rdp = 0
    public var ssh = 0
    public var sftp = 0
    public var ftp = 0
    public var total: Int { rdp + ssh + sftp + ftp }

    public init(_ nodes: [Node]) {
        for n in nodes {
            switch n.kind {
            case .rdp: rdp += 1
            case .ssh: ssh += 1
            case .ftp: if n.encryption == .sftp { sftp += 1 } else { ftp += 1 }
            case .folder: break
            }
        }
    }
}

extension L {
    /// "48 connections  ·  RDP 30  ·  SSH 10  ·  SFTP 5  ·  FTP 3": types without any are left
    /// out; with no connections at all, the hint how to create one. The same line as Orkestro's
    /// (Home, and the empty page when Home is off).
    public static func connectionStats(_ nodes: [Node]) -> String {
        let s = ConnectionStats(nodes)
        if s.total == 0 { return t("home.noConnections") }
        let parts = [("RDP", s.rdp), ("SSH", s.ssh), ("SFTP", s.sftp), ("FTP", s.ftp)].filter { $0.1 > 0 }.map { "\($0.0) \($0.1)" }
        return ([t(s.total == 1 ? "home.totalOne" : "home.total", s.total)] + parts).joined(separator: "  ·  ")
    }
}
