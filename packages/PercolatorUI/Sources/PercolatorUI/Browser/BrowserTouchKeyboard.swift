import Foundation
import PercolatorProtocol

/// Keys and typing over a remote page on iOS (#444). Pure; the touch view feeds it `UIPress` keys (HID usage,
/// characters, `BrowserRemoteKeys` modifier bits) and `UIKeyInput` calls.
///
/// Hardware keys go through the Mac's key table and DOM rules (`BrowserRemoteKeys.key`). Chromium on macOS edits
/// through commands, which on the Mac come from AppKit's key bindings; here `editingCommands` stands in for them.
/// ⌘C/X/V are the clipboard's, ⌘A/Z commands; other ⌘ shortcuts stay with the app (palette, menus). No marked text:
/// an input method's commit arrives as typed text. Modifier keys go alone, as on the Mac (#545).
struct BrowserTouchKeyboard: Sendable {
    enum Press: Equatable, Sendable {
        case send([BrowserRemoteInput])
        case clipboard(BrowserRemoteKeys.ClipboardAction)
        /// Not the page's: the responder chain gets it.
        case unhandled
    }

    /// Keys whose down was sent, by HID usage (their up goes too).
    private var downKeys: [Int: BrowserRemoteInput.Key] = [:]
    /// Presses the clipboard took, by HID usage (their end is swallowed too).
    private var clipboardKeys: Set<Int> = []
    /// The key `repeating` repeats.
    private var repeatKey: Int?

    mutating func press(hidUsage: Int, characters: String?, charactersIgnoringModifiers: String?, modifiers: Int) -> Press {
        guard let macCode = BrowserRemoteKeyTable.macKeyCode(hidUsage: hidUsage), let entry = BrowserRemoteKeyTable.entry(macCode)
        else { return .unhandled }
        let mods = modifiers & BrowserRemoteInput.maxModifiers
        if BrowserHostInput.modifierBit(macCode) != nil, let name = entry.key {
            return remember(hidUsage, .init(type: .down, vk: entry.vk, code: entry.code, key: name, text: "", modifiers: mods, commands: []))
        }
        if let action = BrowserRemoteKeys.clipboardAction(charactersIgnoringModifiers: charactersIgnoringModifiers, modifiers: mods) {
            clipboardKeys.insert(hidUsage)
            repeatKey = nil
            return .clipboard(action)
        }
        var commands = BrowserRemoteKeys.commands(charactersIgnoringModifiers: charactersIgnoringModifiers, modifiers: mods)
        if commands.isEmpty { commands = Self.editingCommands(code: entry.code, modifiers: mods) }
        if commands.isEmpty, mods & BrowserRemoteKeys.command != 0 { return .unhandled }
        guard case .key(var down) = BrowserRemoteKeys.key(
            down: true, entry: entry, characters: characters, charactersIgnoringModifiers: charactersIgnoringModifiers, modifiers: mods)
        else { return .unhandled }
        if !commands.isEmpty {
            down.text = ""
            down.commands = commands
        }
        return remember(hidUsage, down)
    }

    enum Release: Equatable, Sendable {
        /// The up of a key whose down was sent.
        case send(BrowserRemoteInput)
        /// The end of a press the clipboard took: nobody saw its begin, so nobody gets its end.
        case swallowed
        /// Not the page's: the responder chain gets it.
        case unhandled
    }

    mutating func release(hidUsage: Int, modifiers: Int) -> Release {
        if repeatKey == hidUsage { repeatKey = nil }
        if clipboardKeys.remove(hidUsage) != nil { return .swallowed }
        guard let down = downKeys.removeValue(forKey: hidUsage) else { return .unhandled }
        return .send(BrowserRemoteKeys.up(of: down, modifiers: modifiers))
    }

    /// What a held key sends again on each repeat tick: the last pressed non-modifier key's down while it is held (as on
    /// the Mac: an older held key does not resume); nil otherwise. UIKit sends one `pressesBegan` per physical press.
    func repeating() -> BrowserRemoteInput? { repeatKey.flatMap { downKeys[$0] }.map(BrowserRemoteInput.key) }

    /// `insertText`: dropped while a hardware key is down (it already went as a key; UIKit may hand the same press to
    /// `UIKeyInput` too), else `insert`.
    func typed(_ text: String) -> [BrowserRemoteInput] { isTyping ? [] : Self.insert(text) }

    /// `deleteBackward`: as `typed`.
    func deletedBackward() -> [BrowserRemoteInput] { isTyping ? [] : Self.deleteBackward() }

    private var isTyping: Bool { downKeys.keys.contains { !Self.isModifier($0) } }

    private static func isModifier(_ hidUsage: Int) -> Bool {
        BrowserRemoteKeyTable.macKeyCode(hidUsage: hidUsage).flatMap(BrowserHostInput.modifierBit) != nil
    }

    /// Focus left (keyboard hidden, the tab went away): every held key goes up, other keys first, then the modifier
    /// keys, each up clearing its own bit (the Mac's order, `BrowserRemoteTextState.focusLost`).
    mutating func focusLost() -> [BrowserRemoteInput] {
        let modifierBits: (Int) -> Int? = { hid in
            BrowserRemoteKeyTable.macKeyCode(hidUsage: hid).flatMap(BrowserHostInput.modifierBit).map(Int.init)
        }
        let held = downKeys.keys.compactMap { hid in modifierBits(hid).map { (hid: hid, bit: $0) } }
        var mods = held.reduce(0) { $0 | $1.bit }
        var out = downKeys.filter { modifierBits($0.key) == nil }.sorted { $0.key < $1.key }
            .map { BrowserRemoteKeys.up(of: $0.value, modifiers: mods) }
        for (hid, bit) in held.sorted(by: { ($0.bit, $0.hid) > ($1.bit, $1.hid) }) {
            mods &= ~bit
            if let down = downKeys[hid] { out.append(BrowserRemoteKeys.up(of: down, modifiers: mods)) }
        }
        downKeys = [:]
        clipboardKeys = []
        repeatKey = nil
        return out
    }

    /// The software keyboard typed `text` (`insertText`): text as `text` chunks, each newline as Return.
    static func insert(_ text: String) -> [BrowserRemoteInput] {
        var out: [BrowserRemoteInput] = []
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if index > 0 { out += tap(enter, text: "\r", commands: []) }
            out += BrowserRemoteKeys.pasteChunks(String(line)).map(BrowserRemoteInput.text)
        }
        return out
    }

    /// The software keyboard's delete (`deleteBackward`): Backspace with its command.
    static func deleteBackward() -> [BrowserRemoteInput] { tap(backspace, text: "", commands: ["deleteBackward"]) }

    /// AppKit's standard key bindings for the editing keys (what `doCommand(by:)` gets on the Mac): arrows, Delete,
    /// Forward Delete, Home/End/Page keys with ⇧ (extend), ⌥ (word/paragraph), ⌘ (line/document). [] for other keys.
    static func editingCommands(code: String, modifiers: Int) -> [String] {
        let shift = modifiers & BrowserRemoteKeys.shift != 0
        let option = modifiers & BrowserRemoteKeys.option != 0
        let command = modifiers & BrowserRemoteKeys.command != 0
        let extend = { (name: String) in shift ? name + "AndModifySelection" : name }
        let name: String? = switch code {
        case "ArrowLeft": extend(command ? "moveToLeftEndOfLine" : option ? "moveWordLeft" : "moveLeft")
        case "ArrowRight": extend(command ? "moveToRightEndOfLine" : option ? "moveWordRight" : "moveRight")
        case "ArrowUp": extend(command ? "moveToBeginningOfDocument" : option ? "moveToBeginningOfParagraph" : "moveUp")
        case "ArrowDown": extend(command ? "moveToEndOfDocument" : option ? "moveToEndOfParagraph" : "moveDown")
        case "Backspace": command ? "deleteToBeginningOfLine" : option ? "deleteWordBackward" : "deleteBackward"
        case "Delete": command ? "deleteToEndOfLine" : option ? "deleteWordForward" : "deleteForward"
        case "Home": shift ? "moveToBeginningOfDocumentAndModifySelection" : "scrollToBeginningOfDocument"
        case "End": shift ? "moveToEndOfDocumentAndModifySelection" : "scrollToEndOfDocument"
        case "PageUp": shift ? "pageUpAndModifySelection" : "scrollPageUp"
        case "PageDown": shift ? "pageDownAndModifySelection" : "scrollPageDown"
        default: nil
        }
        return name.flatMap { BrowserRemoteInput.allowedCommands.contains($0) ? [$0] : nil } ?? []
    }

    private static let enter = BrowserRemoteKeyTable.entry(36)
    private static let backspace = BrowserRemoteKeyTable.entry(51)

    /// A named key's down (with `text`/`commands`) and up.
    private static func tap(_ entry: BrowserRemoteKeyTable.Entry?, text: String, commands: [String]) -> [BrowserRemoteInput] {
        guard let entry, let name = entry.key else { return [] }
        let down = BrowserRemoteInput.Key(type: .down, vk: entry.vk, code: entry.code, key: name, text: text, modifiers: 0, commands: commands)
        return [.key(down), BrowserRemoteKeys.up(of: down, modifiers: 0)]
    }

    private mutating func remember(_ hidUsage: Int, _ down: BrowserRemoteInput.Key) -> Press {
        downKeys[hidUsage] = down
        repeatKey = Self.isModifier(hidUsage) ? nil : hidUsage
        return .send([.key(down)])
    }
}
