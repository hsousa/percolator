import AppKit
import PercolatorProtocol

/// One recorded `NSTextInputClient` call, replayed by the host inside Chromium's own keyDown (`calls` JSON:
/// `{op:insert|mark|unmark|cmd, s, r, sel}`, ranges `[location, length]` with NSNotFound as -1).
enum BrowserTextCall: Equatable {
    case insert(String, replacement: NSRange)
    case mark(String, selected: NSRange, replacement: NSRange)
    case unmark
    case command(String)

    static func json(_ calls: [BrowserTextCall]) -> String {
        let objects = calls.map(\.object)
        guard let data = try? JSONSerialization.data(withJSONObject: objects, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    private var object: [String: Any] {
        switch self {
        case .insert(let text, let replacement): ["op": "insert", "s": text, "r": Self.pair(replacement)]
        case .mark(let text, let selected, let replacement): ["op": "mark", "s": text, "sel": Self.pair(selected), "r": Self.pair(replacement)]
        case .unmark: ["op": "unmark"]
        case .command(let selector): ["op": "cmd", "sel": selector]
        }
    }

    private static func pair(_ range: NSRange) -> [Int] { [range.location == NSNotFound ? -1 : range.location, range.length] }
}

/// The surface's text input state (#323): records calls during a key press (sent with the key), returns them at once
/// outside one (sent as `text`), mirrors the host's caret/selection/composition so the IME's queries need no round trip,
/// and guesses the composition locally between host reports.
struct BrowserTextInputState {
    private(set) var selectedRange = NSRange(location: 0, length: 0)
    private var marked = NSRange(location: NSNotFound, length: 0)
    private(set) var caretRect = NSRect.zero
    private var pending: [BrowserTextCall]?

    var hasMarkedText: Bool { marked.location != NSNotFound && marked.length > 0 }
    var markedRange: NSRange { hasMarkedText ? marked : NSRange(location: NSNotFound, length: 0) }

    mutating func beginKey() { pending = [] }

    mutating func endKey() -> [BrowserTextCall] {
        defer { pending = nil }
        return pending ?? []
    }

    mutating func insert(_ text: String, replacement: NSRange) -> [BrowserTextCall]? {
        marked = NSRange(location: NSNotFound, length: 0)
        return record(.insert(text, replacement: replacement))
    }

    mutating func setMarked(_ text: String, selected: NSRange, replacement: NSRange) -> [BrowserTextCall]? {
        // No caret known (a host report without `sel`): composing still counts as marked text.
        let start = marked.location != NSNotFound ? marked.location : (selectedRange.location == NSNotFound ? 0 : selectedRange.location)
        marked = text.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: start, length: (text as NSString).length)
        return record(.mark(text, selected: selected, replacement: replacement))
    }

    mutating func unmark() -> [BrowserTextCall]? {
        marked = NSRange(location: NSNotFound, length: 0)
        return record(.unmark)
    }

    mutating func command(_ selector: String) -> [BrowserTextCall]? { record(.command(selector)) }

    /// The host's report wins over the local guess.
    mutating func apply(_ caret: BrowserCaret) {
        selectedRange = caret.sel.map { NSRange(location: $0.location, length: $0.length) } ?? NSRange(location: NSNotFound, length: 0)
        marked = caret.marked.map { NSRange(location: $0.location, length: $0.length) } ?? NSRange(location: NSNotFound, length: 0)
        caretRect = NSRect(x: caret.x, y: caret.y, width: caret.w, height: caret.h)
    }

    mutating func reset() { self = BrowserTextInputState() }

    /// Where the IME candidate window goes: the host's caret (screen points), else `fallback` (the pane's top-left).
    func firstRect(fallback: NSRect) -> NSRect { caretRect.height > 0 ? caretRect : fallback }

    private mutating func record(_ call: BrowserTextCall) -> [BrowserTextCall]? {
        guard pending != nil else { return [call] }
        pending?.append(call)
        return nil
    }
}
