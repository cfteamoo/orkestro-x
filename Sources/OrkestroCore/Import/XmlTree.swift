import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// XML ⇄ JSON values, shaped like Orkestro's (fast-xml-parser): an element with text is a string,
/// an element with children is an object, repeated names become an array, attributes are dropped.
/// Orkestro keeps an imported RDM entry in this shape (`foreign.rdm`), so both apps read each
/// other's data.
public enum XmlTree {
    public struct ParseError: Error, Equatable {
        public var message: String
    }

    /// The document as { rootName: value }. `arrays`: element names that are always arrays.
    public static func parse(_ text: String, arrays: Set<String> = []) throws -> [String: JSONValue] {
        let delegate = Builder(arrays: arrays)
        let parser = XMLParser(data: Data(text.utf8))
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        guard parser.parse() else {
            throw ParseError(message: parser.parserError?.localizedDescription ?? "XML")
        }
        return delegate.root
    }

    final class Builder: NSObject, XMLParserDelegate {
        struct Frame {
            var name: String
            var children: [(String, JSONValue)] = []
            var text = ""
        }

        let arrays: Set<String>
        var stack: [Frame] = []
        var root: [String: JSONValue] = [:]

        init(arrays: Set<String>) { self.arrays = arrays }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            stack.append(Frame(name: name))
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if !stack.isEmpty { stack[stack.count - 1].text += string }
        }

        func parser(_ parser: XMLParser, foundCDATA data: Data) {
            if !stack.isEmpty { stack[stack.count - 1].text += String(decoding: data, as: UTF8.self) }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            guard let f = stack.popLast() else { return }
            let value = Builder.value(f, arrays: arrays)
            if stack.isEmpty {
                root[f.name] = value
            } else {
                stack[stack.count - 1].children.append((f.name, value))
            }
        }

        static func value(_ f: Frame, arrays: Set<String>) -> JSONValue {
            let text = f.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if f.children.isEmpty { return .string(text) }
            var grouped: [String: [JSONValue]] = [:]
            for (k, v) in f.children { grouped[k, default: []].append(v) }
            var obj: [String: JSONValue] = [:]
            for (k, vs) in grouped { obj[k] = vs.count > 1 || arrays.contains(k) ? .array(vs) : vs[0] }
            if !text.isEmpty { obj["#text"] = .string(text) }
            return .object(obj)
        }
    }

    /// Write a value as XML: objects become elements in RDM's own order (plain values A–Z, then
    /// nested ones A–Z), arrays repeat the element, everything else is text.
    public static func write(root name: String, _ value: JSONValue) -> String {
        var out = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n"
        element(name, value, indent: 0, into: &out)
        return out
    }

    static func element(_ name: String, _ value: JSONValue, indent: Int, into out: inout String) {
        let pad = String(repeating: "  ", count: indent)
        switch value {
        case .array(let items):
            for v in items { element(name, v, indent: indent, into: &out) }
        case .object(let o):
            out += "\(pad)<\(name)>\n"
            let keys = o.keys.filter { $0 != "#text" }
            let plain = keys.filter { !isNested(o[$0]!) }.sorted()
            let nested = keys.filter { isNested(o[$0]!) }.sorted()
            for k in plain + nested { element(k, o[k]!, indent: indent + 1, into: &out) }
            out += "\(pad)</\(name)>\n"
        case .null:
            return
        default:
            out += "\(pad)<\(name)>\(escape(text(value)))</\(name)>\n"
        }
    }

    static func isNested(_ v: JSONValue) -> Bool {
        switch v {
        case .object: return true
        case .array(let a): return a.contains { if case .object = $0 { return true }; return false }
        default: return false
        }
    }

    static func text(_ v: JSONValue) -> String {
        switch v {
        case .string(let s): return s
        case .bool(let b): return b ? "true" : "false"
        case .number(let d): return d == d.rounded() && abs(d) < 1e15 ? String(Int64(d)) : String(d)
        default: return ""
        }
    }

    static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for ch in s {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&apos;"
            default: out.append(ch)
            }
        }
        return out
    }
}
