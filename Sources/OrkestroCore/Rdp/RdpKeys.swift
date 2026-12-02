import Foundation

/// Mac keys (virtual key codes, kVK_*) → PC scancodes (set 1) for RDP.
public enum RdpKeys {
    public struct Scan: Equatable, Sendable {
        public var code: Int
        /// The key has the 0xE0 prefix.
        public var extended: Bool

        public init(_ code: Int, ext: Bool = false) {
            self.code = code
            extended = ext
        }
    }

    /// kVK_ISO_Section and kVK_ANSI_Grave: macOS swaps these two on ISO keyboards (European and
    /// Russian MacBooks).
    static let isoSection: UInt16 = 0x0A
    static let grave: UInt16 = 0x32

    /// The scancode for a key, or nil (modifiers and keys without one are handled separately).
    /// - iso: the Mac keyboard is ISO (then the key left of 1 is Backquote and the key between
    ///   left Shift and Z is the "102nd key").
    public static func scan(_ keyCode: UInt16, iso: Bool) -> Scan? {
        var k = keyCode
        if iso {
            if k == isoSection { k = grave } else if k == grave { k = isoSection }
        }
        if k == isoSection { return Scan(0x56) }
        return table[k]
    }

    static let table: [UInt16: Scan] = [
        0x35: Scan(0x01), // Escape
        0x12: Scan(0x02), 0x13: Scan(0x03), 0x14: Scan(0x04), 0x15: Scan(0x05), 0x17: Scan(0x06), // 1–5
        0x16: Scan(0x07), 0x1A: Scan(0x08), 0x1C: Scan(0x09), 0x19: Scan(0x0A), 0x1D: Scan(0x0B), // 6–0
        0x1B: Scan(0x0C), 0x18: Scan(0x0D), 0x33: Scan(0x0E), 0x30: Scan(0x0F), // - = Backspace Tab
        0x0C: Scan(0x10), 0x0D: Scan(0x11), 0x0E: Scan(0x12), 0x0F: Scan(0x13), 0x11: Scan(0x14), // Q W E R T
        0x10: Scan(0x15), 0x20: Scan(0x16), 0x22: Scan(0x17), 0x1F: Scan(0x18), 0x23: Scan(0x19), // Y U I O P
        0x21: Scan(0x1A), 0x1E: Scan(0x1B), 0x24: Scan(0x1C), // [ ] Return
        0x00: Scan(0x1E), 0x01: Scan(0x1F), 0x02: Scan(0x20), 0x03: Scan(0x21), 0x05: Scan(0x22), // A S D F G
        0x04: Scan(0x23), 0x26: Scan(0x24), 0x28: Scan(0x25), 0x25: Scan(0x26), // H J K L
        0x29: Scan(0x27), 0x27: Scan(0x28), 0x32: Scan(0x29), 0x2A: Scan(0x2B), // ; ' ` \
        0x06: Scan(0x2C), 0x07: Scan(0x2D), 0x08: Scan(0x2E), 0x09: Scan(0x2F), 0x0B: Scan(0x30), // Z X C V B
        0x2D: Scan(0x31), 0x2E: Scan(0x32), 0x2B: Scan(0x33), 0x2F: Scan(0x34), 0x2C: Scan(0x35), // N M , . /
        0x43: Scan(0x37), 0x31: Scan(0x39), // keypad *, Space
        0x7A: Scan(0x3B), 0x78: Scan(0x3C), 0x63: Scan(0x3D), 0x76: Scan(0x3E), 0x60: Scan(0x3F), // F1–F5
        0x61: Scan(0x40), 0x62: Scan(0x41), 0x64: Scan(0x42), 0x65: Scan(0x43), 0x6D: Scan(0x44), // F6–F10
        0x47: Scan(0x45), // keypad Clear = Num Lock
        0x59: Scan(0x47), 0x5B: Scan(0x48), 0x5C: Scan(0x49), 0x4E: Scan(0x4A), // keypad 7 8 9 -
        0x56: Scan(0x4B), 0x57: Scan(0x4C), 0x58: Scan(0x4D), 0x45: Scan(0x4E), // keypad 4 5 6 +
        0x53: Scan(0x4F), 0x54: Scan(0x50), 0x55: Scan(0x51), 0x52: Scan(0x52), 0x41: Scan(0x53), // keypad 1 2 3 0 .
        0x67: Scan(0x57), 0x6F: Scan(0x58), // F11 F12
        0x51: Scan(0x59), // keypad =
        0x69: Scan(0x64), 0x6B: Scan(0x65), 0x71: Scan(0x66), 0x6A: Scan(0x67), // F13–F16
        0x40: Scan(0x68), 0x4F: Scan(0x69), 0x50: Scan(0x6A), // F17–F19
        0x5E: Scan(0x73), 0x5D: Scan(0x7D), // JIS _ and ¥
        // Extended (0xE0)
        0x72: Scan(0x52, ext: true), // Help = Insert
        0x75: Scan(0x53, ext: true), // Forward Delete
        0x73: Scan(0x47, ext: true), 0x77: Scan(0x4F, ext: true), // Home End
        0x74: Scan(0x49, ext: true), 0x79: Scan(0x51, ext: true), // Page Up / Down
        0x7E: Scan(0x48, ext: true), 0x7D: Scan(0x50, ext: true), // ↑ ↓
        0x7B: Scan(0x4B, ext: true), 0x7C: Scan(0x4D, ext: true), // ← →
        0x4C: Scan(0x1C, ext: true), 0x4B: Scan(0x35, ext: true), // keypad Enter, keypad /
        0x6E: Scan(0x5D, ext: true) // Context menu
    ]

    /// Which Mac modifier a key code is, and on which side.
    public static func modifier(_ keyCode: UInt16) -> (key: ModKey, right: Bool)? {
        switch keyCode {
        case 0x38: return (.shift, false)
        case 0x3C: return (.shift, true)
        case 0x3B: return (.ctrl, false)
        case 0x3E: return (.ctrl, true)
        case 0x3A: return (.alt, false)
        case 0x3D: return (.alt, true)
        case 0x37: return (.cmd, false)
        case 0x36: return (.cmd, true)
        default: return nil
        }
    }

    public static let capsLock: UInt16 = 0x39

    /// Scancode for a remote modifier; nil = send nothing.
    public static func modifierScan(_ target: ModTarget, right: Bool) -> Scan? {
        switch target {
        case .shift: return Scan(right ? 0x36 : 0x2A)
        case .ctrl: return Scan(0x1D, ext: right)
        case .alt: return Scan(0x38, ext: right)
        case .win: return Scan(right ? 0x5C : 0x5B, ext: true)
        case .none: return nil
        }
    }
}
