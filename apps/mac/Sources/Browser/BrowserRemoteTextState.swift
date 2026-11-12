import AppKit
import PercolatorProtocol

/// Key + text input state of one remote surface (pure; the view feeds it its NSTextInputClient calls). A key press runs
/// `beginKey` -> the input context's calls -> `endKey`: a plain key goes as ONE key down carrying the text it typed (the
/// page sees keydown/keypress/input); while composing (IME, dead key) keys go to the IME only: marked text goes as
/// `compose`, the commit as `text`, no key events. Text outside a key press (palette, dictation) goes as `text`.
struct BrowserRemoteTextState {
    /// The marked (composing) text, "" when none.
    private(set) var marked = ""
    /// Selection inside `marked` (UTF-16), as the IME set it.
    private(set) var markedSelection = NSRange(location: 0, length: 0)
    /// Keys whose down was sent (their up goes too), by key code.
    private(set) var downKeys: [UInt16: BrowserRemoteInput.Key] = [:]
    private var inKey = false
    private var composedAtBegin = false
    private var composedDuringKey = false
    private var keyInserted: String?
    private var keyCommands: [String] = []

    var hasMarkedText: Bool { !marked.isEmpty }
    var markedRange: NSRange { hasMarkedText ? NSRange(location: 0, length: marked.utf16.count) : NSRange(location: NSNotFound, length: 0) }
    var selectedRange: NSRange { hasMarkedText ? markedSelection : NSRange(location: 0, length: 0) }

    mutating func beginKey() {
        inKey = true
        composedAtBegin = hasMarkedText
        composedDuringKey = false
        keyInserted = nil
        keyCommands = []
    }

    /// `doCommand(by:)` (selector name): inside a key press an allowed editing command rides on its down (unique, at
    /// most `maxCommands`); outside one, or one not allowed, dropped. A composing key sends no key, so none either.
    mutating func command(_ selector: String) {
        guard inKey, let name = BrowserRemoteInputMapping.command(forSelector: selector), !keyCommands.contains(name),
              keyCommands.count < BrowserRemoteInput.maxCommands
        else { return }
        keyCommands.append(name)
    }

    /// `insertText`: inside a plain key press it rides on the key; a commit of marked text, or text outside a key press,
    /// goes as `text`.
    mutating func insert(_ text: String) -> [BrowserRemoteInput] {
        let committing = hasMarkedText
        marked = ""
        markedSelection = NSRange(location: 0, length: 0)
        guard !text.isEmpty else { return committing ? [Self.cancelCompose] : [] }
        if inKey, !committing, !composedAtBegin {
            keyInserted = (keyInserted ?? "") + text
            return []
        }
        if inKey { composedDuringKey = true }
        return BrowserRemoteInputMapping.pasteChunks(text).map(BrowserRemoteInput.text)
    }

    /// `setMarkedText`: a composition update (empty text = cancelled). Offsets clamped into the (byte-capped) text.
    mutating func setMarked(_ text: String, selected: NSRange) -> [BrowserRemoteInput] {
        if inKey { composedDuringKey = true }
        let capped = BrowserRemoteInputMapping.truncated(text, maxBytes: BrowserRemoteInput.maxComposeBytes)
        let units = capped.utf16.count
        let start = selected.location == NSNotFound ? units : min(max(selected.location, 0), units)
        let end = min(start + max(selected.length, 0), units)
        let wasComposing = hasMarkedText
        marked = capped
        markedSelection = NSRange(location: start, length: end - start)
        if capped.isEmpty { return wasComposing ? [Self.cancelCompose] : [] }
        return [.compose(.init(text: capped, start: start, end: end))]
    }

    /// `unmarkText`: the IME ended the composition without new text (the page keeps what it shows: an empty compose
    /// would cancel it, so the marked text is committed).
    mutating func unmark() -> [BrowserRemoteInput] {
        guard hasMarkedText else { return [] }
        let text = marked
        marked = ""
        markedSelection = NSRange(location: 0, length: 0)
        if inKey { composedDuringKey = true }
        return [.text(text)]
    }

    /// After the input context handled the key. `key` = `BrowserRemoteInputMapping.key(down: true, …)` of the event (nil
    /// unmapped).
    mutating func endKey(keyCode: UInt16, key: BrowserRemoteInput?) -> [BrowserRemoteInput] {
        let commands = keyCommands
        defer {
            inKey = false
            keyInserted = nil
            keyCommands = []
        }
        let inserted = keyInserted
        if composedAtBegin || composedDuringKey || hasMarkedText {
            // The IME took the key; a commit already went as `text`.
            return []
        }
        guard case .key(var down)? = key else {
            return inserted.map { BrowserRemoteInputMapping.pasteChunks($0).map(BrowserRemoteInput.text) } ?? []
        }
        var out: [BrowserRemoteInput] = []
        if let inserted {
            if inserted.utf8.count <= BrowserHostInput.maxCharsBytes {
                down.text = inserted
            } else {
                down.text = ""
                out = BrowserRemoteInputMapping.pasteChunks(inserted).map(BrowserRemoteInput.text)
            }
        } else if down.text != "\r" {
            // No insertion (a command like moveLeft:, or nothing): the key alone. Return keeps its "\r".
            down.text = ""
        }
        down.commands = commands
        downKeys[keyCode] = down
        return [.key(down)] + out
    }

    /// A key down that bypasses the input context (commands): remembered for its up.
    mutating func sentDown(_ input: BrowserRemoteInput, keyCode: UInt16) {
        if case .key(let key) = input, key.type == .down { downKeys[keyCode] = key }
    }

    /// The up of a key whose down was sent; nil otherwise (IME-consumed keys never send an up).
    mutating func keyUp(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> BrowserRemoteInput? {
        guard let down = downKeys.removeValue(forKey: keyCode) else { return nil }
        return BrowserRemoteInputMapping.up(of: down, flags: flags)
    }

    /// A modifier key's `flagsChanged` (#545, `BrowserRemoteInputMapping.modifierKey`): a down is held until its up or
    /// focus loss; an up goes even without a sent down (pressed before this view had focus). Other codes: nil.
    mutating func modifier(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> BrowserRemoteInput? {
        guard let input = BrowserRemoteInputMapping.modifierKey(keyCode: keyCode, flags: flags), case .key(let key) = input else { return nil }
        downKeys[keyCode] = key.type == .down ? key : nil
        return input
    }

    /// Focus left the surface (or the view left its window): every held key goes up, an open composition is cancelled
    /// (the IME discards it on this Mac too). Other keys first (with the held modifiers' bits), then each modifier key,
    /// highest bit first, each clearing its own bit (= `BrowserTabModel.modifierUps`).
    mutating func focusLost() -> [BrowserRemoteInput] {
        let held = downKeys.keys.compactMap { code in BrowserHostInput.modifierBit(code).map { (code: code, bit: Int($0)) } }
        var mods = held.reduce(0) { $0 | $1.bit }
        var out = downKeys.filter { BrowserHostInput.modifierBit($0.key) == nil }.sorted { $0.key < $1.key }
            .map { BrowserRemoteInputMapping.up(of: $0.value, modifiers: mods & BrowserRemoteInput.maxModifiers) }
        for (code, bit) in held.sorted(by: { ($0.bit, $0.code) > ($1.bit, $1.code) }) {
            mods &= ~bit
            if let down = downKeys[code] {
                out.append(BrowserRemoteInputMapping.up(of: down, modifiers: mods & BrowserRemoteInput.maxModifiers))
            }
        }
        downKeys = [:]
        if hasMarkedText { out.append(Self.cancelCompose) }
        self = BrowserRemoteTextState()
        return out
    }

    /// A paste over an open composition: only the composition goes (an empty compose); held keys stay down (they get
    /// their own ups).
    mutating func cancelComposition() -> [BrowserRemoteInput] {
        guard hasMarkedText else { return [] }
        marked = ""
        markedSelection = NSRange(location: 0, length: 0)
        return [Self.cancelCompose]
    }

    static let cancelCompose = BrowserRemoteInput.compose(.init(text: "", start: 0, end: 0))
}
