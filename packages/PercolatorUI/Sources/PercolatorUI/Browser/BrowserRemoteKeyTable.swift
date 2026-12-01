import Foundation

/// Mac virtual key code (or a HID usage, iOS) -> Windows virtual key + DOM `code` (+ DOM `key` and text for named keys). ANSI layout codes
/// (other layouts report the same physical codes; `key` comes from the produced character).
public enum BrowserRemoteKeyTable {
    public struct Entry: Equatable, Sendable {
        public let vk: Int
        public let code: String
        /// nil = printable: `key` is the produced character.
        public let key: String?
        /// Text a named key types ("\r" for Return/Enter), nil = none.
        public let text: String?
    }

    /// By Mac virtual key code (`NSEvent.keyCode`).
    public static func entry(_ keyCode: UInt16) -> Entry? { table[keyCode] }

    /// By USB HID keyboard usage (`UIKey.keyCode`, #444), through the Mac code of the same physical key.
    public static func entry(hidUsage: Int) -> Entry? { hidToMac[hidUsage].flatMap { table[$0] } }

    /// The Mac virtual key code of the physical key a HID keyboard usage (page 7) names; nil for keys the table lacks.
    public static func macKeyCode(hidUsage: Int) -> UInt16? { hidToMac[hidUsage] }

    private static func named(_ vk: Int, _ code: String, _ key: String, text: String? = nil) -> Entry {
        Entry(vk: vk, code: code, key: key, text: text)
    }

    private static func printable(_ vk: Int, _ code: String) -> Entry { Entry(vk: vk, code: code, key: nil, text: nil) }

    private static let table: [UInt16: Entry] = {
        var t: [UInt16: Entry] = [:]
        let letters: [(UInt16, Character)] = [
            (0, "A"), (11, "B"), (8, "C"), (2, "D"), (14, "E"), (3, "F"), (5, "G"), (4, "H"), (34, "I"), (38, "J"), (40, "K"),
            (37, "L"), (46, "M"), (45, "N"), (31, "O"), (35, "P"), (12, "Q"), (15, "R"), (1, "S"), (17, "T"), (32, "U"),
            (9, "V"), (13, "W"), (7, "X"), (16, "Y"), (6, "Z"),
        ]
        for (code, letter) in letters { t[code] = printable(Int(letter.asciiValue ?? 0), "Key\(letter)") }
        let digits: [(UInt16, Int)] = [(29, 0), (18, 1), (19, 2), (20, 3), (21, 4), (23, 5), (22, 6), (26, 7), (28, 8), (25, 9)]
        for (code, digit) in digits { t[code] = printable(48 + digit, "Digit\(digit)") }
        let keypad: [(UInt16, Int)] = [(82, 0), (83, 1), (84, 2), (85, 3), (86, 4), (87, 5), (88, 6), (89, 7), (91, 8), (92, 9)]
        for (code, digit) in keypad { t[code] = printable(96 + digit, "Numpad\(digit)") }
        t[27] = printable(189, "Minus")
        t[24] = printable(187, "Equal")
        t[33] = printable(219, "BracketLeft")
        t[30] = printable(221, "BracketRight")
        t[42] = printable(220, "Backslash")
        t[41] = printable(186, "Semicolon")
        t[39] = printable(222, "Quote")
        t[43] = printable(188, "Comma")
        t[47] = printable(190, "Period")
        t[44] = printable(191, "Slash")
        t[50] = printable(192, "Backquote")
        t[10] = printable(226, "IntlBackslash")
        t[65] = printable(110, "NumpadDecimal")
        t[67] = printable(106, "NumpadMultiply")
        t[69] = printable(107, "NumpadAdd")
        t[75] = printable(111, "NumpadDivide")
        t[78] = printable(109, "NumpadSubtract")
        t[81] = printable(187, "NumpadEqual")
        t[49] = Entry(vk: 32, code: "Space", key: nil, text: nil)
        t[36] = named(13, "Enter", "Enter", text: "\r")
        t[76] = named(13, "NumpadEnter", "Enter", text: "\r")
        t[48] = named(9, "Tab", "Tab")
        t[51] = named(8, "Backspace", "Backspace")
        t[117] = named(46, "Delete", "Delete")
        t[53] = named(27, "Escape", "Escape")
        t[71] = named(12, "NumLock", "Clear")
        t[114] = named(45, "Insert", "Insert")
        t[115] = named(36, "Home", "Home")
        t[119] = named(35, "End", "End")
        t[116] = named(33, "PageUp", "PageUp")
        t[121] = named(34, "PageDown", "PageDown")
        t[123] = named(37, "ArrowLeft", "ArrowLeft")
        t[124] = named(39, "ArrowRight", "ArrowRight")
        t[125] = named(40, "ArrowDown", "ArrowDown")
        t[126] = named(38, "ArrowUp", "ArrowUp")
        // Modifier keys alone (#545, `BrowserRemoteInputMapping.modifierKey` only; `key` never maps them). Meta vk as
        // Chromium on macOS reports them: left 91, right 93.
        t[0x38] = named(16, "ShiftLeft", "Shift")
        t[0x3C] = named(16, "ShiftRight", "Shift")
        t[0x3B] = named(17, "ControlLeft", "Control")
        t[0x3E] = named(17, "ControlRight", "Control")
        t[0x3A] = named(18, "AltLeft", "Alt")
        t[0x3D] = named(18, "AltRight", "Alt")
        t[0x37] = named(91, "MetaLeft", "Meta")
        t[0x36] = named(93, "MetaRight", "Meta")
        t[0x39] = named(20, "CapsLock", "CapsLock")
        let functions: [(UInt16, Int)] = [
            (122, 1), (120, 2), (99, 3), (118, 4), (96, 5), (97, 6), (98, 7), (100, 8), (101, 9), (109, 10), (103, 11), (111, 12),
        ]
        for (code, n) in functions { t[code] = named(111 + n, "F\(n)", "F\(n)") }
        return t
    }()

    /// USB HID keyboard usage (page 7) -> the Mac virtual key code of the same physical key (ANSI positions).
    private static let hidToMac: [Int: UInt16] = {
        var m: [Int: UInt16] = [:]
        let letters: [UInt16] = [0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6]
        for (index, code) in letters.enumerated() { m[0x04 + index] = code }  // a...z
        let digits: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]
        for (index, code) in digits.enumerated() { m[0x1E + index] = code }  // 1...9, 0
        let functions: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        for (index, code) in functions.enumerated() { m[0x3A + index] = code }  // F1...F12
        let keypad: [UInt16] = [83, 84, 85, 86, 87, 88, 89, 91, 92, 82]
        for (index, code) in keypad.enumerated() { m[0x59 + index] = code }  // keypad 1...9, 0
        let rest: [Int: UInt16] = [
            0x28: 36, 0x29: 53, 0x2A: 51, 0x2B: 48, 0x2C: 49, 0x2D: 27, 0x2E: 24, 0x2F: 33, 0x30: 30, 0x31: 42, 0x33: 41,
            0x34: 39, 0x35: 50, 0x36: 43, 0x37: 47, 0x38: 44, 0x39: 0x39, 0x49: 114, 0x4A: 115, 0x4B: 116, 0x4C: 117,
            0x4D: 119, 0x4E: 121, 0x4F: 124, 0x50: 123, 0x51: 125, 0x52: 126, 0x53: 71, 0x54: 75, 0x55: 67, 0x56: 78,
            0x57: 69, 0x58: 76, 0x63: 65, 0x64: 10, 0x67: 81,
            0xE0: 0x3B, 0xE1: 0x38, 0xE2: 0x3A, 0xE3: 0x37, 0xE4: 0x3E, 0xE5: 0x3C, 0xE6: 0x3D, 0xE7: 0x36,
        ]
        m.merge(rest) { $1 }
        return m
    }()
}
