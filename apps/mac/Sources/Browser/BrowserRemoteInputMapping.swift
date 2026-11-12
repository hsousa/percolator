import AppKit
import PercolatorProtocol

/// Native event fields -> remote viewer input (#317, `BrowserRemoteInput`). Positions/deltas are page fractions
/// (`BrowserVideoMapping`); modifiers use the `input` op's order (shift 1, control 2, option 4, command 8; the host
/// converts to CDP's); key codes go as Windows virtual keys + DOM `code`/`key` (the host dispatches CDP key events).
enum BrowserRemoteInputMapping {
    /// `mouse(_:button:…)` with no button (a hover move).
    static let noButton = -1

    enum ClipboardAction: Equatable { case copy, cut, paste }

    /// shift 1, control 2, option 4, command 8 (= `BrowserInputMapping.mods`, the local host's order); caps lock,
    /// fn and numeric-pad flags ignored.
    static func modifiers(_ flags: NSEvent.ModifierFlags) -> Int {
        Int(BrowserInputMapping.mods(flags)) & BrowserRemoteInput.maxModifiers
    }

    /// `NSEvent.buttonNumber` -> page button: 0 left, 1 right, 2 middle, `noButton` none; extra buttons (3, 4: back/
    /// forward) nil (not sent: the page would read them as a middle click).
    static func button(_ number: Int) -> BrowserRemoteInput.Button? {
        switch number {
        case noButton: BrowserRemoteInput.Button.none
        case 0: .left
        case 1: .right
        case 2: .middle
        default: nil
        }
    }

    /// `button` = `NSEvent.buttonNumber` (`button(_:)`; nil for extra buttons) or `noButton`. Moves carry clicks 0
    /// (drags = a move with the held button); down/up clicks pinned to 1...3. Fractions pinned to 0...1.
    static func mouse(
        _ type: BrowserRemoteInput.MouseType, button: Int, clicks: Int, at fraction: CGPoint, flags: NSEvent.ModifierFlags
    ) -> BrowserRemoteInput? {
        guard let mapped = Self.button(button) else { return nil }
        let count = type == .move ? 0 : min(max(clicks, 1), 3)
        return .mouse(.init(type: type, button: type == .move ? mapped : (mapped == .none ? .left : mapped),
                            x: pin(fraction.x), y: pin(fraction.y), clicks: count, modifiers: modifiers(flags)))
    }

    /// `delta` = the page-fraction delta of `scrollingDeltaX/Y` (AppKit sign: positive = content moves down/right),
    /// flipped to CDP's (positive dy scrolls down) and clamped to +-`maxWheel`. Zero or non-finite: nil.
    static func wheel(at fraction: CGPoint, delta: CGSize, flags: NSEvent.ModifierFlags) -> BrowserRemoteInput? {
        guard delta.width.isFinite, delta.height.isFinite, delta.width != 0 || delta.height != 0 else { return nil }
        let limit = BrowserRemoteInput.maxWheel
        return .wheel(.init(x: pin(fraction.x), y: pin(fraction.y), dx: min(max(-Double(delta.width), -limit), limit),
                            dy: min(max(-Double(delta.height), -limit), limit), modifiers: modifiers(flags)))
    }

    /// A key down/up. `text` = what the key types (printable `characters`, Return "\r"); none with ⌘/⌃ (shortcuts), on
    /// key up, or for control characters. Modifier keys (`modifierKey`) and unmapped key codes (fn, media): nil.
    static func key(
        down: Bool, keyCode: UInt16, characters: String?, charactersIgnoringModifiers: String?, flags: NSEvent.ModifierFlags
    ) -> BrowserRemoteInput? {
        guard BrowserHostInput.modifierBit(keyCode) == nil, let entry = BrowserRemoteKeyTable.entry(keyCode) else { return nil }
        let mods = modifiers(flags)
        let shortcut = flags.contains(.command) || flags.contains(.control)
        let typed = printable(characters)
        let name: String
        let text: String
        if let named = entry.key {
            name = named
            text = (down && !shortcut && entry.text != nil) ? (entry.text ?? "") : ""
        } else {
            // DOM `key` = the produced character (layout, shift, option), else the base one; a dead key reads "Dead".
            // A produced string too long for a key name (an input method's output) names the base key instead.
            let fits = { (value: String?) in value.flatMap { $0.utf8.count <= BrowserRemoteInput.maxNameBytes ? $0 : nil } }
            name = fits(typed) ?? fits(printable(charactersIgnoringModifiers)) ?? ((characters ?? "").isEmpty ? "Dead" : "Unidentified")
            text = (down && !shortcut) ? (typed ?? "") : ""
        }
        let fittedText = text.utf8.count <= BrowserHostInput.maxCharsBytes ? text : ""
        return .key(.init(type: down ? .down : .up, vk: entry.vk, code: entry.code, key: name, text: fittedText, modifiers: mods,
                          commands: []))
    }

    /// A modifier key's `flagsChanged` as its key alone (#545): down while its flag is set, the local rule
    /// (`BrowserInputMapping.modifierKey`, #373: one ⇧ let go while the other is held is another down; Caps Lock is down
    /// while on). No text, no commands (`BrowserRemoteInput.modifierKeys`). Fn and other codes: nil.
    static func modifierKey(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> BrowserRemoteInput? {
        guard let bit = BrowserHostInput.modifierBit(keyCode), let entry = BrowserRemoteKeyTable.entry(keyCode), let name = entry.key
        else { return nil }
        let down = BrowserInputMapping.mods(flags) & bit != 0
        return .key(.init(type: down ? .down : .up, vk: entry.vk, code: entry.code, key: name, text: "", modifiers: modifiers(flags),
                          commands: []))
    }

    /// ⌘C copy, ⌘X cut, ⌘V paste (exactly ⌘, ⇧⌘V paste too); never sent as a key. Matched on the character the key
    /// types without modifiers (as menus do), never the key code: on Dvorak/AZERTY ⌘C is another physical key.
    static func clipboardAction(charactersIgnoringModifiers: String?, flags: NSEvent.ModifierFlags) -> ClipboardAction? {
        switch (shortcutCharacter(charactersIgnoringModifiers), significant(flags)) {
        case ("c", [.command]): .copy
        case ("x", [.command]): .cut
        case ("v", [.command]), ("v", [.command, .shift]): .paste
        default: nil
        }
    }

    /// ⌘A selectAll, ⌘Z undo, ⇧⌘Z redo (shortcuts AppKit sends to menus, not `doCommand(by:)`); else []. Matched on
    /// the character, like `clipboardAction`.
    static func commands(charactersIgnoringModifiers: String?, flags: NSEvent.ModifierFlags) -> [String] {
        switch (shortcutCharacter(charactersIgnoringModifiers), significant(flags)) {
        case ("a", [.command]): ["selectAll"]
        case ("z", [.command]): ["undo"]
        case ("z", [.command, .shift]): ["redo"]
        default: []
        }
    }

    /// The lowercased character of a shortcut key (⇧ reports "Z"); nil unless exactly one character.
    private static func shortcutCharacter(_ characters: String?) -> String? {
        guard let characters, characters.count == 1 else { return nil }
        return characters.lowercased()
    }

    /// The CDP command for an AppKit editing selector (`doCommand(by:)` during a key: "moveLeft:" → "moveLeft") when the
    /// daemon allows it (`BrowserRemoteInput.allowedCommands`: navigation/deletion/selection); clipboard, kill ring, text
    /// insertion (bare Tab/Return already do the right thing; insertTab would type a tab), unknown: nil.
    static func command(forSelector selector: String) -> String? {
        guard selector.hasSuffix(":") else { return nil }
        let name = String(selector.dropLast())
        return BrowserRemoteInput.allowedCommands.contains(name) ? name : nil
    }

    /// Editing keys whose ⌘ form is the page's (⌘-arrows, ⌘⌫, ⌘⌦, Home/End/Page keys): AppKit names their command.
    private static let editingKeyCodes: Set<UInt16> = [123, 124, 125, 126, 51, 117, 115, 119, 116, 121]

    /// Whether `keyDown` hands the key to the input context (then the page): every key without ⌘, and the editing
    /// keys with it; other ⌘-keys stay the app's (menus).
    static func keyReachesPage(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        !flags.contains(.command) || editingKeyCodes.contains(keyCode)
    }

    /// A key that runs `commands`: key down without text (the host runs the editing command), nil when unmapped.
    static func commandKey(keyCode: UInt16, charactersIgnoringModifiers: String?, flags: NSEvent.ModifierFlags) -> BrowserRemoteInput? {
        let names = commands(charactersIgnoringModifiers: charactersIgnoringModifiers, flags: flags)
        guard !names.isEmpty,
              case .key(var key)? = key(down: true, keyCode: keyCode, characters: charactersIgnoringModifiers,
                                        charactersIgnoringModifiers: charactersIgnoringModifiers, flags: flags)
        else { return nil }
        key.text = ""
        key.commands = names
        return .key(key)
    }

    /// The up of a key down that was sent (same vk/code/key, no text).
    static func up(of down: BrowserRemoteInput.Key, flags: NSEvent.ModifierFlags) -> BrowserRemoteInput {
        up(of: down, modifiers: modifiers(flags))
    }

    static func up(of down: BrowserRemoteInput.Key, modifiers: Int) -> BrowserRemoteInput {
        .key(.init(type: .up, vk: down.vk, code: down.code, key: down.key, text: "", modifiers: modifiers, commands: []))
    }

    /// Paste text as `.text` chunks of at most `maxTextBytes` (UTF-8), split between characters (a grapheme is never
    /// cut); more than `maxPasteBytes` in all is cut there (at a character boundary).
    static let maxPasteBytes = 1 << 20

    static func pasteChunks(_ text: String, chunkBytes: Int = BrowserRemoteInput.maxTextBytes,
                            totalBytes: Int = maxPasteBytes) -> [String] {
        var chunks: [String] = []
        var current = ""
        var currentBytes = 0
        var total = 0
        for character in text {
            let bytes = character.utf8.count
            guard total + bytes <= totalBytes else { break }
            guard bytes <= chunkBytes else { continue }  // one character larger than a chunk can't be sent
            if currentBytes + bytes > chunkBytes {
                chunks.append(current)
                current = ""
                currentBytes = 0
            }
            current.append(character)
            currentBytes += bytes
            total += bytes
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    /// `text` cut to at most `maxBytes` UTF-8 bytes at a character boundary.
    static func truncated(_ text: String, maxBytes: Int) -> String {
        guard text.utf8.count > maxBytes else { return text }
        var out = ""
        var bytes = 0
        for character in text {
            let size = character.utf8.count
            guard bytes + size <= maxBytes else { break }
            out.append(character)
            bytes += size
        }
        return out
    }

    private static func significant(_ flags: NSEvent.ModifierFlags) -> NSEvent.ModifierFlags {
        flags.intersection([.shift, .control, .option, .command])
    }

    private static func pin(_ value: CGFloat) -> Double { value.isFinite ? min(max(Double(value), 0), 1) : 0 }

    /// A single printable string (no C0/DEL/private-use function-key chars), else nil.
    private static func printable(_ characters: String?) -> String? {
        guard let characters, !characters.isEmpty else { return nil }
        let bad = characters.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F || (0xF700...0xF8FF).contains($0.value) }
        return bad ? nil : characters
    }
}
