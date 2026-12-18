import Foundation

/// X11 / RFB keysym constants and Unicode-to-keysym conversion for macOS Screen Sharing.
public enum RFBKeysym {
    // Special keys
    public static let backSpace: UInt32 = 0xFF08
    public static let tab: UInt32 = 0xFF09
    public static let returnKey: UInt32 = 0xFF0D
    public static let escape: UInt32 = 0xFF1B
    public static let home: UInt32 = 0xFF50
    public static let left: UInt32 = 0xFF51
    public static let up: UInt32 = 0xFF52
    public static let right: UInt32 = 0xFF53
    public static let down: UInt32 = 0xFF54
    public static let pageUp: UInt32 = 0xFF55
    public static let pageDown: UInt32 = 0xFF56
    public static let end: UInt32 = 0xFF57
    public static let delete: UInt32 = 0xFFFF
    public static let space: UInt32 = 0x0020
    public static let grave: UInt32 = 0x0060

    // Modifiers for macOS Screen Sharing (RFB 3.889):
    // Apple screensharingd maps Super_L (0xFFEB) -> Command, Meta_L (0xFFE7) -> Option,
    // Control_L (0xFFE3) -> Control, Shift_L (0xFFE1) -> Shift.
    public static let shiftLeft: UInt32 = 0xFFE1
    public static let controlLeft: UInt32 = 0xFFE3
    public static let optionLeft: UInt32 = 0xFFE7
    public static let altLeft: UInt32 = 0xFFE9
    public static let commandLeft: UInt32 = 0xFFEB

    // Function keys
    public static let f1: UInt32 = 0xFFBE
    public static let f2: UInt32 = 0xFFBF
    public static let f3: UInt32 = 0xFFC0
    public static let f4: UInt32 = 0xFFC1
    public static let f5: UInt32 = 0xFFC2
    public static let f6: UInt32 = 0xFFC3
    public static let f7: UInt32 = 0xFFC4
    public static let f8: UInt32 = 0xFFC5
    public static let f9: UInt32 = 0xFFC6
    public static let f10: UInt32 = 0xFFC7
    public static let f11: UInt32 = 0xFFC8
    public static let f12: UInt32 = 0xFFC9

    /// Converts a Unicode scalar from iOS/iPadOS keyboard input into an RFB keysym.
    public static func keysym(for scalar: Unicode.Scalar) -> UInt32? {
        switch scalar.value {
        case 0x08, 0x7F:
            return backSpace
        case 0x09:
            return tab
        case 0x0A, 0x0D:
            return returnKey
        case 0x1B:
            return escape
        case 0x20...0x7E:
            return scalar.value
        case 0xA0...0xFF:
            return scalar.value
        case 0x100...0x10FFFF:
            return 0x0100_0000 | scalar.value
        default:
            return nil
        }
    }

    /// Converts a String into a sequence of RFB keysyms (normalizing CRLF to a single Return).
    public static func keysyms(for text: String) -> [UInt32] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        return normalized.unicodeScalars.compactMap { keysym(for: $0) }
    }
}
