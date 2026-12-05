import Crypto
import Foundation

#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// The few facts the trust check needs from a server certificate, read straight from its DER:
/// who it names, who issued it, and a pin of its public key. No signature is checked here.
public struct X509Info: Sendable, Equatable {
    /// Common name of the subject and of the issuer.
    public var subjectName: String?
    public var issuerName: String?
    /// Subject and issuer are the same name: the server made the certificate itself.
    public var selfIssued: Bool
    /// Subject alternative names.
    public var dnsNames: [String]
    public var ipAddresses: [[UInt8]]
    /// base64 SHA-256 of the SubjectPublicKeyInfo (what curl's "sha256//" pin compares).
    public var publicKeyPin: String

    public init?(der: Data) {
        let b = [UInt8](der)
        var top = DerReader(b, 0..<b.count)
        guard let cert = top.next(), cert.tag == 0x30 else { return nil }
        var inCert = DerReader(b, cert.content)
        guard let tbs = inCert.next(), tbs.tag == 0x30 else { return nil }
        var r = DerReader(b, tbs.content)
        guard var item = r.next() else { return nil }
        // [0] version (absent in version 1 certificates), then the serial number.
        if item.tag == 0xA0 {
            guard let serial = r.next() else { return nil }
            item = serial
        }
        guard item.tag == 0x02,
              let signature = r.next(), signature.tag == 0x30,
              let issuer = r.next(), issuer.tag == 0x30,
              let validity = r.next(), validity.tag == 0x30,
              let subject = r.next(), subject.tag == 0x30,
              let spki = r.next(), spki.tag == 0x30
        else { return nil }
        subjectName = Self.commonName(b, subject.content)
        issuerName = Self.commonName(b, issuer.content)
        selfIssued = b[issuer.whole] == b[subject.whole]
        publicKeyPin = Data(SHA256.hash(data: Data(b[spki.whole]))).base64EncodedString()
        var dns: [String] = []
        var ips: [[UInt8]] = []
        while let extra = r.next() {
            // [3] extensions: SEQUENCE OF Extension { OID, critical?, OCTET STRING }.
            guard extra.tag == 0xA3 else { continue }
            var wrap = DerReader(b, extra.content)
            guard let list = wrap.next(), list.tag == 0x30 else { break }
            var exts = DerReader(b, list.content)
            while let ext = exts.next() {
                var e = DerReader(b, ext.content)
                guard let oid = e.next(), oid.tag == 0x06, Array(b[oid.content]) == [0x55, 0x1D, 0x11] else { continue }
                var value = e.next()
                if value?.tag == 0x01 { value = e.next() }
                guard let v = value, v.tag == 0x04 else { continue }
                var inner = DerReader(b, v.content)
                guard let names = inner.next(), names.tag == 0x30 else { continue }
                var n = DerReader(b, names.content)
                while let name = n.next() {
                    if name.tag == 0x82 { dns.append(String(decoding: b[name.content], as: UTF8.self)) }
                    if name.tag == 0x87 { ips.append(Array(b[name.content])) }
                }
            }
        }
        dnsNames = dns
        ipAddresses = ips
    }

    /// Does the certificate name this address? An IP address must be listed among the alternative
    /// names; a host name is compared with the DNS names (the common name when there are none),
    /// where "*." stands for exactly one label.
    public func matches(host: String) -> Bool {
        var h = host.trimmingCharacters(in: .whitespaces).lowercased()
        if h.hasPrefix("[") && h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        if h.hasSuffix(".") { h.removeLast() }
        if h.isEmpty { return false }
        if let ip = Self.ipBytes(h) { return ipAddresses.contains(ip) }
        let names = dnsNames.isEmpty ? [subjectName].compactMap { $0 } : dnsNames
        for raw in names {
            var p = raw.lowercased()
            if p.hasSuffix(".") { p.removeLast() }
            if p == h { return true }
            if p.hasPrefix("*.") {
                let suffix = String(p.dropFirst())
                if h.hasSuffix(suffix) {
                    let label = h.dropLast(suffix.count)
                    if !label.isEmpty && !label.contains(".") { return true }
                }
            }
        }
        return false
    }

    /// "192.0.2.1" or "2001:db8::1" as bytes; nil for a host name.
    static func ipBytes(_ host: String) -> [UInt8]? {
        var a4 = in_addr()
        if inet_pton(AF_INET, host, &a4) == 1 { return withUnsafeBytes(of: a4) { Array($0) } }
        var a6 = in6_addr()
        if inet_pton(AF_INET6, host, &a6) == 1 { return withUnsafeBytes(of: a6) { Array($0) } }
        return nil
    }

    /// The last CN of a Name (SEQUENCE OF SET OF { OID, value }).
    private static func commonName(_ b: [UInt8], _ range: Range<Int>) -> String? {
        var found: String?
        var name = DerReader(b, range)
        while let rdn = name.next() {
            guard rdn.tag == 0x31 else { continue }
            var set = DerReader(b, rdn.content)
            while let pair = set.next() {
                var p = DerReader(b, pair.content)
                guard let oid = p.next(), oid.tag == 0x06, Array(b[oid.content]) == [0x55, 0x04, 0x03], let v = p.next() else { continue }
                let bytes = Array(b[v.content])
                if v.tag == 0x1E {
                    // BMPString: UTF-16, big-endian.
                    var units: [UInt16] = []
                    var i = 0
                    while i + 1 < bytes.count {
                        units.append(UInt16(bytes[i]) << 8 | UInt16(bytes[i + 1]))
                        i += 2
                    }
                    found = String(decoding: units, as: UTF16.self)
                } else {
                    found = String(decoding: bytes, as: UTF8.self)
                }
            }
        }
        return found
    }
}

/// Walks the elements of one DER value. Every length is checked against the enclosing range,
/// so damaged or hostile data ends the walk instead of reading past it.
struct DerReader {
    struct Element {
        var tag: UInt8
        /// The value's bytes, and the whole element with its header.
        var content: Range<Int>
        var whole: Range<Int>
    }

    private let bytes: [UInt8]
    private var pos: Int
    private let end: Int

    init(_ bytes: [UInt8], _ range: Range<Int>) {
        self.bytes = bytes
        pos = range.lowerBound
        end = range.upperBound
    }

    mutating func next() -> Element? {
        guard end - pos >= 2 else { return nil }
        let start = pos
        let tag = bytes[pos]
        // Tags above 30 take more bytes; certificates have none where this reader looks.
        guard tag & 0x1F != 0x1F else {
            pos = end
            return nil
        }
        var len = Int(bytes[pos + 1])
        var p = pos + 2
        if len & 0x80 != 0 {
            let n = len & 0x7F
            guard n >= 1, n <= 4, end - p >= n else {
                pos = end
                return nil
            }
            len = 0
            for i in 0..<n { len = len << 8 | Int(bytes[p + i]) }
            p += n
        }
        guard len <= end - p else {
            pos = end
            return nil
        }
        pos = p + len
        return Element(tag: tag, content: p..<(p + len), whole: start..<(p + len))
    }
}
