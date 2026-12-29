import AppKit
import PercolatorProtocol
import PercolatorUI

/// Native event fields -> remote viewer input (#317, `BrowserRemoteInput`). Positions/deltas are page fractions
/// (`BrowserVideoMapping`); modifiers use the `input` op's order (shift 1, control 2, option 4, command 8; the host
/// converts to CDP's); key codes go as Windows virtual keys + DOM `code`/`key` (the host dispatches CDP key events).
enum BrowserRemoteInputMapping {
    /// `mouse(_:button:…)` with no button (a hover move).
    static let noButton = -1

    typealias ClipboardAction = BrowserRemoteKeys.ClipboardAction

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
        return BrowserRemotePointer.mouse(type, button: mapped, clicks: clicks, at: fraction, modifiers: modifiers(flags))
    }

    /// `delta` = the page-fraction delta of `scrollingDeltaX/Y` (AppKit sign: positive = content moves down/right),
    /// flipped to CDP's (positive dy scrolls down) and clamped to +-`maxWheel`. Zero or non-finite: nil.
    static func wheel(at fraction: CGPoint, delta: CGSize, flags: NSEvent.ModifierFlags) -> BrowserRemoteInput? {
        BrowserRemotePointer.wheel(at: fraction, delta: delta, modifiers: modifiers(flags))
    }

    /// A key down/up (`BrowserRemoteKeys.key`). Modifier keys (`modifierKey`) and unmapped key codes (fn, media): nil.
    static func key(
        down: Bool, keyCode: UInt16, characters: String?, charactersIgnoringModifiers: String?, flags: NSEvent.ModifierFlags
    ) -> BrowserRemoteInput? {
        guard BrowserHostInput.modifierBit(keyCode) == nil, let entry = BrowserRemoteKeyTable.entry(keyCode) else { return nil }
        return BrowserRemoteKeys.key(down: down, entry: entry, characters: characters,
                                     charactersIgnoringModifiers: charactersIgnoringModifiers, modifiers: modifiers(flags))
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

    /// `BrowserRemoteKeys.clipboardAction` (matched on the character, never the key code).
    static func clipboardAction(charactersIgnoringModifiers: String?, flags: NSEvent.ModifierFlags) -> ClipboardAction? {
        BrowserRemoteKeys.clipboardAction(charactersIgnoringModifiers: charactersIgnoringModifiers, modifiers: modifiers(flags))
    }

    /// `BrowserRemoteKeys.commands`: shortcuts AppKit sends to menus, not `doCommand(by:)`.
    static func commands(charactersIgnoringModifiers: String?, flags: NSEvent.ModifierFlags) -> [String] {
        BrowserRemoteKeys.commands(charactersIgnoringModifiers: charactersIgnoringModifiers, modifiers: modifiers(flags))
    }

    /// The CDP command for an AppKit editing selector (`doCommand(by:)` during a key; `BrowserRemoteKeys`).
    static func command(forSelector selector: String) -> String? { BrowserRemoteKeys.command(forSelector: selector) }

    /// Editing keys whose ⌘ form is the page's (⌘-arrows, ⌘⌫, ⌘⌦, Home/End/Page keys): AppKit names their command.
    private static let editingKeyCodes: Set<UInt16> = [123, 124, 125, 126, 51, 117, 115, 119, 116, 121]

    static func isEditingKey(_ keyCode: UInt16) -> Bool { editingKeyCodes.contains(keyCode) }

    /// Whether `keyDown` hands the key to the input context (then the page): every key without ⌘, and the editing
    /// keys with it; other ⌘-keys stay the app's (menus).
    static func keyReachesPage(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        !flags.contains(.command) || isEditingKey(keyCode)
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
        BrowserRemoteKeys.up(of: down, modifiers: modifiers)
    }

    static let maxPasteBytes = BrowserRemoteKeys.maxPasteBytes

    static func pasteChunks(_ text: String, chunkBytes: Int = BrowserRemoteInput.maxTextBytes,
                            totalBytes: Int = maxPasteBytes) -> [String] {
        BrowserRemoteKeys.pasteChunks(text, chunkBytes: chunkBytes, totalBytes: totalBytes)
    }

    static func truncated(_ text: String, maxBytes: Int) -> String { BrowserRemoteKeys.truncated(text, maxBytes: maxBytes) }
}
