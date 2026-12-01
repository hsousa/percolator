import Foundation
import PercolatorProtocol

/// Key and text rules of the remote viewers both apps share (#317 Mac, #444 iOS): DOM `key`/text of a key press,
/// clipboard and editing shortcuts, paste chunks. Modifiers are the `input` op's bits (shift 1, control 2, option 4,
/// command 8; `BrowserRemoteInput.maxModifiers`); each app turns its own flags into them.
public enum BrowserRemoteKeys {
    public static let shift = 1
    public static let control = 2
    public static let option = 4
    public static let command = 8

    public enum ClipboardAction: Equatable, Sendable { case copy, cut, paste }

    /// A key down/up of `entry`. `text` = what the key types (printable `characters`, Return "\r"); none with ⌘/⌃
    /// (shortcuts), on key up, or for control characters.
    public static func key(
        down: Bool, entry: BrowserRemoteKeyTable.Entry, characters: String?, charactersIgnoringModifiers: String?, modifiers: Int
    ) -> BrowserRemoteInput {
        let mods = modifiers & BrowserRemoteInput.maxModifiers
        let shortcut = mods & (command | control) != 0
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

    /// ⌘C copy, ⌘X cut, ⌘V paste (exactly ⌘, ⇧⌘V paste too); never sent as a key. Matched on the character the key
    /// types without modifiers (as menus do), never the key code: on Dvorak/AZERTY ⌘C is another physical key.
    public static func clipboardAction(charactersIgnoringModifiers: String?, modifiers: Int) -> ClipboardAction? {
        switch (shortcutCharacter(charactersIgnoringModifiers), modifiers & BrowserRemoteInput.maxModifiers) {
        case ("c", command): .copy
        case ("x", command): .cut
        case ("v", command), ("v", command | shift): .paste
        default: nil
        }
    }

    /// ⌘A selectAll, ⌘Z undo, ⇧⌘Z redo; else []. Matched on the character, like `clipboardAction`.
    public static func commands(charactersIgnoringModifiers: String?, modifiers: Int) -> [String] {
        switch (shortcutCharacter(charactersIgnoringModifiers), modifiers & BrowserRemoteInput.maxModifiers) {
        case ("a", command): ["selectAll"]
        case ("z", command): ["undo"]
        case ("z", command | shift): ["redo"]
        default: []
        }
    }

    /// The CDP command for an editing selector name ("moveLeft:" → "moveLeft") when the daemon allows it
    /// (`BrowserRemoteInput.allowedCommands`: navigation/deletion/selection); others nil.
    public static func command(forSelector selector: String) -> String? {
        guard selector.hasSuffix(":") else { return nil }
        let name = String(selector.dropLast())
        return BrowserRemoteInput.allowedCommands.contains(name) ? name : nil
    }

    /// The up of a key down that was sent (same vk/code/key, no text).
    public static func up(of down: BrowserRemoteInput.Key, modifiers: Int) -> BrowserRemoteInput {
        .key(.init(type: .up, vk: down.vk, code: down.code, key: down.key, text: "", modifiers: modifiers & BrowserRemoteInput.maxModifiers,
                   commands: []))
    }

    /// Paste text as `.text` chunks of at most `maxTextBytes` (UTF-8), split between characters (a grapheme is never
    /// cut); more than `maxPasteBytes` in all is cut there (at a character boundary).
    public static let maxPasteBytes = 1 << 20

    public static func pasteChunks(_ text: String, chunkBytes: Int = BrowserRemoteInput.maxTextBytes,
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
    public static func truncated(_ text: String, maxBytes: Int) -> String {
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

    /// The lowercased character of a shortcut key (⇧ reports "Z"); nil unless exactly one character.
    private static func shortcutCharacter(_ characters: String?) -> String? {
        guard let characters, characters.count == 1 else { return nil }
        return characters.lowercased()
    }

    /// A single printable string (no C0/DEL/private-use function-key chars), else nil.
    static func printable(_ characters: String?) -> String? {
        guard let characters, !characters.isEmpty else { return nil }
        let bad = characters.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F || (0xF700...0xF8FF).contains($0.value) }
        return bad ? nil : characters
    }
}
