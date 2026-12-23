import Foundation

// The RDP helper's protocol (native/rdp-helper/helper.c): [u8 type][u32 len, big-endian][payload]
// both ways. Helper → app on its stdout, app → helper on its stdin.

/// What the helper sends.
public enum RdpEvent: Sendable, Equatable {
    case size(width: Int, height: Int)
    /// RGBA, alpha 255.
    case tile(x: Int, y: Int, width: Int, height: Int, rgba: Data)
    /// End of a frame: the tiles since the last one are drawn together.
    case frameEnd
    /// "key=value" lines for Connection Info.
    case info(String)
    case clipboard(String)
    case cursorNew(id: UInt32, width: Int, height: Int, hotX: Int, hotY: Int, rgba: Data)
    case cursorSet(id: UInt32)
    /// The server put another cursor in this one's place: it won't be set any more.
    case cursorGone(id: UInt32)
    case cursorHide
    case cursorDefault
    /// "connected", "retrying", "error: …", "closed" …
    case log(String)
    /// Files copied on the server: lines "isDir\tsize\trelative/path".
    case files(String)
    case fileProgress(upload: Bool, index: Int, count: Int, done: Int64, total: Int64)
    case filesDone(folder: String)
    case filesError(String)
    /// An image copied on the server: PNG (false) or DIB (true).
    case image(dib: Bool, data: Data)
    /// The server pastes the Mac image: answer with `imageData`.
    case imageRequest(dib: Bool)
    /// Certificate check on: the server's chain (PEM); answer with `certAnswer`.
    case certificate(host: String, port: Int, pem: String)
    case unknown(type: UInt8)
}

/// Collects pipe chunks and cuts whole messages out of them. Read messages are only dropped from
/// the front now and then, so big tiles arriving in many chunks are not copied over and over.
public struct RdpFrameReader {
    private var buffer = [UInt8]()
    private var start = 0

    public init() {}

    public var buffered: Int { buffer.count - start }

    public mutating func push(_ chunk: Data) {
        if start > 0 && (start >= buffer.count || start > 4 * 1024 * 1024) {
            buffer.removeFirst(start)
            start = 0
        }
        buffer.append(contentsOf: chunk)
    }

    /// The next complete message, or nil until more data arrives.
    public mutating func next() -> (type: UInt8, payload: Data)? {
        guard buffer.count - start >= 5 else { return nil }
        let s = start
        let len = Int(buffer[s + 1]) << 24 | Int(buffer[s + 2]) << 16 | Int(buffer[s + 3]) << 8 | Int(buffer[s + 4])
        guard buffer.count - s >= 5 + len else { return nil }
        let type = buffer[s]
        let payload = Data(buffer[(s + 5)..<(s + 5 + len)])
        start = s + 5 + len
        if start == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            start = 0
        }
        return (type, payload)
    }
}

public enum RdpProtocol {
    // MARK: helper → app

    public static func event(type: UInt8, payload p: Data) -> RdpEvent {
        let b = [UInt8](p)
        func u16(_ i: Int) -> Int { Int(b[i]) << 8 | Int(b[i + 1]) }
        func u32(_ i: Int) -> UInt32 { UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3]) }
        func u64(_ i: Int) -> Int64 { Int64(bitPattern: UInt64(u32(i)) << 32 | UInt64(u32(i + 4))) }
        func text(_ from: Int = 0) -> String { String(decoding: b.dropFirst(from), as: UTF8.self) }
        switch type {
        case 1 where b.count >= 4: return .size(width: u16(0), height: u16(2))
        case 2 where b.count >= 8:
            return .tile(x: u16(0), y: u16(2), width: u16(4), height: u16(6), rgba: p.subdata(in: (p.startIndex + 8)..<p.endIndex))
        case 3: return .info(text())
        case 4: return .clipboard(text())
        case 5 where b.count >= 12:
            return .cursorNew(id: u32(0), width: u16(4), height: u16(6), hotX: u16(8), hotY: u16(10),
                              rgba: p.subdata(in: (p.startIndex + 12)..<p.endIndex))
        case 6 where b.count >= 4: return .cursorSet(id: u32(0))
        case 7: return .cursorHide
        case 8: return .cursorDefault
        case 9: return .log(text())
        case 10: return .files(text())
        case 11 where b.count >= 25:
            return .fileProgress(upload: b[0] == 1, index: Int(u32(1)), count: Int(u32(5)), done: u64(9), total: u64(17))
        case 12: return .filesDone(folder: text())
        case 13: return .filesError(text())
        case 14: return .frameEnd
        case 15 where b.count >= 1: return .image(dib: b[0] == 1, data: p.subdata(in: (p.startIndex + 1)..<p.endIndex))
        case 16 where b.count >= 1: return .imageRequest(dib: b[0] == 1)
        case 17:
            // host \n port \n flags \n PEM
            let lines = text().components(separatedBy: "\n")
            let host = lines.first ?? ""
            let port = lines.count > 1 ? Int(lines[1]) ?? 0 : 0
            let pem = lines.count > 3 ? lines[3...].joined(separator: "\n") : ""
            return .certificate(host: host, port: port, pem: pem)
        case 18 where b.count >= 4: return .cursorGone(id: u32(0))
        default: return .unknown(type: type)
        }
    }

    // MARK: app → helper

    static func message(_ type: UInt8, _ payload: [UInt8]) -> Data {
        var d = Data(capacity: 5 + payload.count)
        d.append(type)
        let n = UInt32(payload.count)
        d.append(contentsOf: [UInt8(n >> 24), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)])
        d.append(contentsOf: payload)
        return d
    }

    static func be16(_ v: Int) -> [UInt8] {
        let u = UInt16(truncatingIfNeeded: v)
        return [UInt8(u >> 8), UInt8(u & 0xFF)]
    }

    static func be32(_ v: UInt32) -> [UInt8] {
        [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]
    }

    public static func mouse(flags: Int, x: Int, y: Int) -> Data { message(1, be16(flags) + be16(x) + be16(y)) }
    public static func key(flags: Int, scancode: Int) -> Data { message(2, be16(flags) + be16(scancode)) }

    /// Size request; desktop / device scale for High DPI (100 = normal).
    public static func resize(width: Int, height: Int, desktopScale: Int = 100, deviceScale: Int = 100) -> Data {
        message(3, be16(max(0, min(0xFFFF, width))) + be16(max(0, min(0xFFFF, height)))
            + be16(max(100, min(500, desktopScale))) + be16(deviceScale))
    }

    public static func unicode(flags: Int, code: UInt16) -> Data { message(4, be16(flags) + be16(Int(code))) }

    /// delta in RDP units (120 = one notch; positive = up / right).
    public static func wheel(delta: Int, horizontal: Bool) -> Data {
        message(5, be16(max(-32768, min(32767, delta))) + [horizontal ? 1 : 0])
    }

    /// Mac clipboard text larger than this is not sent (the helper accepts up to 32 MB).
    public static let maxClipboardBytes = 32 * 1024 * 1024

    /// Mac clipboard text ("" = cleared); nil when it is too large to send.
    public static func clipboard(_ text: String) -> Data? {
        let b = Array(text.utf8)
        return b.count > maxClipboardBytes ? nil : message(6, b)
    }

    public static func filesDownload(into folder: String) -> Data { message(7, Array(folder.utf8)) }
    public static func filesLocal(_ paths: [String]) -> Data { message(8, Array(paths.joined(separator: "\n").utf8)) }
    public static func filesDismiss() -> Data { message(9, []) }

    /// Lock keys as on the Mac: Caps Lock from the event, Num Lock always on.
    public static func syncLocks(capsLock: Bool) -> Data { message(10, be32((capsLock ? 0x04 : 0) | 0x02)) }

    public static func xmouse(flags: Int, x: Int, y: Int) -> Data { message(11, be16(flags) + be16(x) + be16(y)) }
    public static func imageOffer() -> Data { message(12, []) }
    public static func imageData(_ data: Data?) -> Data { message(13, [UInt8](data ?? Data())) }
    public static func certAnswer(_ accept: Bool) -> Data { message(14, [accept ? 1 : 0]) }
    /// The first message after the start: the password (may be empty).
    public static func password(_ password: String) -> Data { message(15, Array(password.utf8)) }
    /// Can the tab be seen? If not, the server stops sending the picture; the session goes on.
    public static func picture(_ on: Bool) -> Data { message(16, [on ? 1 : 0]) }
}

/// RDP input constants (MS-RDPBCGR).
public enum RdpInput {
    public static let keyRelease = 0x8000
    public static let keyExtended = 0x0100

    public static let ptrMove = 0x0800
    public static let ptrDown = 0x8000
    public static let ptrLeft = 0x1000
    public static let ptrRight = 0x2000
    public static let ptrMiddle = 0x4000
    /// Extended mouse buttons (back / forward).
    public static let xDown = 0x8000
    public static let xBack = 0x0001
    public static let xForward = 0x0002

    public static let notch = 120

    /// Ctrl+Alt+Del as the real key combination (it can't be typed on a Mac).
    public static func ctrlAltDel() -> [Data] {
        let ctrl = 0x1D, alt = 0x38, del = 0x53
        return [
            RdpProtocol.key(flags: 0, scancode: ctrl),
            RdpProtocol.key(flags: 0, scancode: alt),
            RdpProtocol.key(flags: keyExtended, scancode: del),
            RdpProtocol.key(flags: keyExtended | keyRelease, scancode: del),
            RdpProtocol.key(flags: keyRelease, scancode: alt),
            RdpProtocol.key(flags: keyRelease, scancode: ctrl)
        ]
    }
}
