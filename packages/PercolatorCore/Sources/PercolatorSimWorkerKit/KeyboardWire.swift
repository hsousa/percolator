// Pure keyboard builders for the `text` op: characters and named keys → HID keyboard usages (page 0x07, US layout)
// → the guest dtuhidd keyboard feature's messages. No libxpc, testable value for value. Message kind and payload
// fields found in the iOS 27.0 runtime's dtuhidd and verified live (Xcode 27, see docs/internals/sim-worker.md); envelope as the
// digitizer's (`DigitizerWire`).

import Foundation

/// One key press: `usage` on the keyboard page, with left shift held around it when `shift`.
public struct KeyStroke: Equatable, Sendable {
    public var usage: UInt64
    public var shift: Bool

    public init(usage: UInt64, shift: Bool = false) {
        self.usage = usage
        self.shift = shift
    }
}

/// The named keys `text {keys}` accepts (the allow-list).
public enum KeyboardKey: String, CaseIterable, Sendable {
    case `return`, delete, tab, escape, space, left, right, up, down

    public var usage: UInt64 {
        switch self {
        case .return: 0x28
        case .escape: 0x29
        case .delete: 0x2A
        case .tab: 0x2B
        case .space: 0x2C
        case .right: 0x4F
        case .left: 0x50
        case .down: 0x51
        case .up: 0x52
        }
    }
}

/// US layout: printable ASCII, newline (return) and tab. Anything else has no stroke (the op refuses the text).
enum KeyboardLayout {
    static func stroke(for character: Character) -> KeyStroke? {
        if character == "\n" || character == "\r\n" || character == "\r" { return KeyStroke(usage: KeyboardKey.return.usage) }
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1, scalar.isASCII else {
            return nil
        }
        let code = scalar.value
        switch code {
        case 0x61...0x7A: return KeyStroke(usage: 0x04 + UInt64(code - 0x61)) // a-z
        case 0x41...0x5A: return KeyStroke(usage: 0x04 + UInt64(code - 0x41), shift: true) // A-Z
        case 0x31...0x39: return KeyStroke(usage: 0x1E + UInt64(code - 0x31)) // 1-9
        case 0x30: return KeyStroke(usage: 0x27) // 0
        default: return symbols[character]
        }
    }

    private static let symbols: [Character: KeyStroke] = {
        var table: [Character: KeyStroke] = ["\t": KeyStroke(usage: 0x2B), " ": KeyStroke(usage: 0x2C)]
        // Shifted digit row.
        for (index, character) in "!@#$%^&*()".enumerated() { table[character] = KeyStroke(usage: 0x1E + UInt64(index), shift: true) }
        // (unshifted, shifted, usage)
        let pairs: [(Character, Character, UInt64)] = [
            ("-", "_", 0x2D), ("=", "+", 0x2E), ("[", "{", 0x2F), ("]", "}", 0x30), ("\\", "|", 0x31),
            (";", ":", 0x33), ("'", "\"", 0x34), ("`", "~", 0x35), (",", "<", 0x36), (".", ">", 0x37), ("/", "?", 0x38),
        ]
        for (plain, shifted, usage) in pairs {
            table[plain] = KeyStroke(usage: usage)
            table[shifted] = KeyStroke(usage: usage, shift: true)
        }
        return table
    }()
}

/// `text {text, keys?}` arguments → strokes: the text's characters, then the named keys, in order.
enum TextOpArgs {
    static let maxCharacters = 1000
    static let maxKeys = 100
    static let maxStrokes = maxCharacters + maxKeys

    /// "invalid text": empty with no keys, over 1000 characters, or a character outside `KeyboardLayout`.
    /// "invalid key": a `keys` item (comma separated, spaces trimmed) not in `KeyboardKey`, an empty item, or more
    /// than `maxKeys` (100) items.
    static func strokes(_ args: [String: String]) throws(HIDOpArgs.Invalid) -> [KeyStroke] {
        let text = args["text"] ?? ""
        let names = (args["keys"] ?? "").isEmpty ? [] : (args["keys"] ?? "").split(separator: ",", omittingEmptySubsequences: false)
        guard text.count <= maxCharacters, !(text.isEmpty && names.isEmpty) else { throw .init(message: "invalid text") }
        var strokes: [KeyStroke] = []
        for character in text {
            guard let stroke = KeyboardLayout.stroke(for: character) else { throw .init(message: "invalid text") }
            strokes.append(stroke)
        }
        guard names.count <= maxKeys else { throw .init(message: "invalid key") }
        for name in names {
            guard let key = KeyboardKey(rawValue: name.trimmingCharacters(in: .whitespaces)) else {
                throw .init(message: "invalid key")
            }
            strokes.append(KeyStroke(usage: key.usage))
        }
        return strokes
    }
}

/// One keyboard report: `usage` pressed (`down`) or released.
struct KeyAction: Equatable, Sendable {
    var usage: UInt64
    var down: Bool
}

/// The guest dtuhidd keyboard feature (a sibling of the digitizer's, own guest service and link).
enum KeyboardWire {
    static let featureIdentifier = "com.apple.coredevice.feature.remote.hid.keyboard"
    static let leftShift: UInt64 = 0xE1

    /// Press/release order: a shifted stroke is shift down, key down, key up, shift up.
    static func actions(for strokes: [KeyStroke]) -> [KeyAction] {
        strokes.flatMap { stroke -> [KeyAction] in
            let key = [KeyAction(usage: stroke.usage, down: true), KeyAction(usage: stroke.usage, down: false)]
            guard stroke.shift else { return key }
            return [KeyAction(usage: leftShift, down: true)] + key + [KeyAction(usage: leftShift, down: false)]
        }
    }

    /// Keys still held after `sent` (a send failed part way): their releases, last pressed first.
    static func releases(afterSending sent: some Sequence<KeyAction>) -> [KeyAction] {
        var held: [UInt64] = []
        for action in sent {
            held.removeAll { $0 == action.usage }
            if action.down { held.append(action.usage) }
        }
        return held.reversed().map { KeyAction(usage: $0, down: false) }
    }

    /// Transmits `actions` in order. On a failure at position `i` (a barrier timeout may mean the message WAS
    /// delivered) releases everything pressed in `actions[0...i]`, last pressed first (releasing an unpressed key is
    /// harmless; release failures ignored), then rethrows.
    static func send(_ actions: [KeyAction], transmit: (KeyAction) throws(HIDError) -> Void) throws(HIDError) {
        for (index, action) in actions.enumerated() {
            do throws(HIDError) {
                try transmit(action)
            } catch {
                for release in releases(afterSending: actions.prefix(index + 1)) { try? transmit(release) }
                throw error
            }
        }
    }

    /// `IndigoKeyboardButtonEvent {usageCode, state 1 down / 2 up}` (keyboard page implied).
    static func message(_ action: KeyAction) -> XPCValue {
        DigitizerWire.envelope(featureIdentifier, "IndigoKeyboardButtonEvent",
                               ["usageCode": .unsigned(action.usage), "state": .unsigned(action.down ? 1 : 2)])
    }
}
