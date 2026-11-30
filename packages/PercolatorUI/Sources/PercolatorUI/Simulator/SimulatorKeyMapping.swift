#if os(macOS)
import AppKit
#endif

/// One unit of host keyboard input for the device (#348): printable text, or a named key of the worker's `text` op
/// allow-list (`return, delete, tab, escape, left, right, up, down`).
public enum SimulatorKeyAction: Equatable, Sendable {
    case text(String)
    case key(String)
}

/// Host `keyDown` → device keystrokes. Pure: `SimulatorInputView.keyDown` feeds it the event's fields.
/// Sends the character the Mac layout produced (Option included: layouts like Portuguese or German need it for
/// @ # [ ] { } | \); non-ASCII, other control characters and function keys yield nothing but are consumed (no beep),
/// Cmd and Ctrl combinations are not ours and go back to the app.
public enum SimulatorKeyMapping {
    /// Virtual key codes with a named device key.
    static let named: [UInt16: String] = [
        36: "return", 76: "return", 51: "delete", 48: "tab", 53: "escape",
        123: "left", 124: "right", 125: "down", 126: "up",
    ]
    static let space: UInt16 = 49

    /// What `keyDown` does with one event.
    public enum Disposition: Equatable, Sendable {
        /// Forward these (never empty).
        case send([SimulatorKeyAction])
        /// Recognized but nothing to forward (non-ASCII, function key, dead key): swallow, no system beep.
        case dropped
        /// Cmd or Ctrl: not ours, the responder chain handles it.
        case passThrough
    }

    #if os(macOS)
    public static func disposition(characters: String?, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Disposition {
        guard modifiers.isDisjoint(with: [.command, .control]) else { return .passThrough }
        if keyCode == space { return .send([.text(" ")]) }
        if let name = named[keyCode] { return .send([.key(name)]) }
        // Function keys (arrows excluded above, forward delete, F-keys, home/end...) arrive as private-use characters.
        guard let characters, !characters.isEmpty else { return .dropped }
        var text = ""
        for scalar in characters.unicodeScalars where (0x20...0x7E).contains(scalar.value) {
            text.unicodeScalars.append(scalar)
        }
        return text.isEmpty ? .dropped : .send([.text(text)])
    }

    /// Actions for one event; consecutive text is coalesced into one `.text`. Empty = nothing to forward.
    public static func actions(characters: String?, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> [SimulatorKeyAction] {
        if case .send(let actions) = disposition(characters: characters, keyCode: keyCode, modifiers: modifiers) { return actions }
        return []
    }
    #endif

    /// Pasted text as one `.text`: printable ASCII, tab and newline (CR and CRLF become newline); the rest is dropped.
    /// Empty = nothing to paste. Chunking to the worker's limits is the session's.
    public static func pasteActions(_ string: String?) -> [SimulatorKeyAction] {
        guard let string else { return [] }
        var text = ""
        var previousCR = false
        for scalar in string.unicodeScalars {
            defer { previousCR = scalar == "\r" }
            switch scalar.value {
            case 0x0D: text.unicodeScalars.append("\n")
            case 0x0A: if !previousCR { text.unicodeScalars.append("\n") }
            case 0x09, 0x20...0x7E: text.unicodeScalars.append(scalar)
            default: break
            }
        }
        return text.isEmpty ? [] : [.text(text)]
    }

    /// Merges neighbouring `.text` actions (for callers batching several events).
    public static func coalesced(_ actions: [SimulatorKeyAction]) -> [SimulatorKeyAction] {
        var result: [SimulatorKeyAction] = []
        for action in actions {
            if case .text(let more) = action, case .text(let text)? = result.last {
                result[result.count - 1] = .text(text + more)
            } else {
                result.append(action)
            }
        }
        return result
    }

    /// Splits ordered actions into `simulator.text` calls (text first, then keys, so a text after a key starts a new
    /// call): `(text, keys)` pairs in order.
    public static func requests(_ actions: [SimulatorKeyAction]) -> [(text: String, keys: [String])] {
        var result: [(text: String, keys: [String])] = []
        for action in coalesced(actions) {
            switch action {
            case .text(let text):
                if let last = result.last, last.keys.isEmpty {
                    result[result.count - 1].text += text
                } else {
                    result.append((text, []))
                }
            case .key(let name):
                if result.isEmpty { result.append(("", [name])) } else { result[result.count - 1].keys.append(name) }
            }
        }
        return result
    }
}
