import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// Keys and typing over a remote page on iOS (#444): hardware keys by HID usage (the Mac's key table and DOM rules),
/// AppKit's editing key bindings as commands, ⌘C/X/V to the clipboard; the software keyboard's text, delete and return.
@Suite(.timeLimit(.minutes(1))) struct BrowserTouchKeyboardTests {
    // HID keyboard usages (page 7).
    static let keyA = 0x04, keyC = 0x06, keyK = 0x0E, keyV = 0x19, keyX = 0x1B, keyZ = 0x1D
    static let enter = 0x28, backspace = 0x2A, tab = 0x2B, deleteForward = 0x4C
    static let right = 0x4F, left = 0x50, down = 0x51, up = 0x52, home = 0x4A, leftShift = 0xE1, leftCommand = 0xE3
    static let shift = BrowserRemoteKeys.shift, option = BrowserRemoteKeys.option, command = BrowserRemoteKeys.command

    private func keys(_ press: BrowserTouchKeyboard.Press) -> [BrowserRemoteInput.Key] {
        guard case .send(let inputs) = press else { return [] }
        return inputs.compactMap { if case .key(let key) = $0 { key } else { nil } }
    }

    @Test func aLetterTypesItsCharacterAndGoesUpOnRelease() throws {
        var keyboard = BrowserTouchKeyboard()
        let down = try #require(keys(keyboard.press(hidUsage: Self.keyA, characters: "a", charactersIgnoringModifiers: "a", modifiers: 0)).first)
        #expect(down == .init(type: .down, vk: 65, code: "KeyA", key: "a", text: "a", modifiers: 0, commands: []))
        #expect(keyboard.release(hidUsage: Self.keyA, modifiers: 0)
            == .send(.key(.init(type: .up, vk: 65, code: "KeyA", key: "a", text: "", modifiers: 0, commands: []))))
        #expect(keyboard.release(hidUsage: Self.keyA, modifiers: 0) == .unhandled, "one up per down")
    }

    @Test func shiftedLettersNameTheProducedCharacter() throws {
        var keyboard = BrowserTouchKeyboard()
        let down = try #require(keys(keyboard.press(hidUsage: Self.keyA, characters: "A", charactersIgnoringModifiers: "a",
                                                     modifiers: Self.shift)).first)
        #expect(down.key == "A" && down.text == "A" && down.modifiers == Self.shift)
    }

    /// Chromium on macOS edits only through commands: arrows, delete and their ⇧/⌥/⌘ forms carry AppKit's bindings.
    @Test func editingKeysCarryTheirCommands() throws {
        func commands(_ hid: Int, _ modifiers: Int) throws -> [String] {
            var keyboard = BrowserTouchKeyboard()
            let down = try #require(keys(keyboard.press(hidUsage: hid, characters: nil, charactersIgnoringModifiers: nil,
                                                         modifiers: modifiers)).first)
            #expect(down.text.isEmpty)
            return down.commands
        }
        #expect(try commands(Self.left, 0) == ["moveLeft"])
        #expect(try commands(Self.right, Self.shift) == ["moveRightAndModifySelection"])
        #expect(try commands(Self.left, Self.option) == ["moveWordLeft"])
        #expect(try commands(Self.right, Self.option | Self.shift) == ["moveWordRightAndModifySelection"])
        #expect(try commands(Self.left, Self.command) == ["moveToLeftEndOfLine"])
        #expect(try commands(Self.up, Self.command) == ["moveToBeginningOfDocument"])
        #expect(try commands(Self.down, Self.command | Self.shift) == ["moveToEndOfDocumentAndModifySelection"])
        #expect(try commands(Self.up, 0) == ["moveUp"])
        #expect(try commands(Self.backspace, 0) == ["deleteBackward"])
        #expect(try commands(Self.backspace, Self.option) == ["deleteWordBackward"])
        #expect(try commands(Self.backspace, Self.command) == ["deleteToBeginningOfLine"])
        #expect(try commands(Self.deleteForward, 0) == ["deleteForward"])
        #expect(try commands(Self.home, 0) == ["scrollToBeginningOfDocument"])
        for names in [try commands(Self.left, Self.command | Self.option)] {
            #expect(names.allSatisfy(BrowserRemoteInput.allowedCommands.contains), "only commands the daemon allows")
        }
    }

    @Test func returnTypesACarriageReturnAndTabMovesFocus() throws {
        var keyboard = BrowserTouchKeyboard()
        let enter = try #require(keys(keyboard.press(hidUsage: Self.enter, characters: "\r", charactersIgnoringModifiers: "\r", modifiers: 0)).first)
        #expect(enter.key == "Enter" && enter.text == "\r" && enter.commands.isEmpty)
        let tab = try #require(keys(keyboard.press(hidUsage: Self.tab, characters: "\t", charactersIgnoringModifiers: "\t", modifiers: 0)).first)
        #expect(tab.key == "Tab" && tab.text.isEmpty)
    }

    @Test func clipboardShortcutsNeverReachThePageAsKeys() {
        var keyboard = BrowserTouchKeyboard()
        #expect(keyboard.press(hidUsage: Self.keyC, characters: "c", charactersIgnoringModifiers: "c", modifiers: Self.command) == .clipboard(.copy))
        #expect(keyboard.press(hidUsage: Self.keyX, characters: "x", charactersIgnoringModifiers: "x", modifiers: Self.command) == .clipboard(.cut))
        #expect(keyboard.press(hidUsage: Self.keyV, characters: "v", charactersIgnoringModifiers: "v", modifiers: Self.command) == .clipboard(.paste))
        #expect(keyboard.release(hidUsage: Self.keyC, modifiers: Self.command) == .swallowed,
                "no down went, so no up; the responder chain never saw the down either")
        #expect(keyboard.release(hidUsage: Self.keyC, modifiers: 0) == .unhandled, "once")
    }

    @Test func selectAllAndUndoGoAsCommandsWithoutText() throws {
        var keyboard = BrowserTouchKeyboard()
        let all = try #require(keys(keyboard.press(hidUsage: Self.keyA, characters: "a", charactersIgnoringModifiers: "a", modifiers: Self.command)).first)
        #expect(all.commands == ["selectAll"] && all.text.isEmpty)
        let redo = try #require(keys(keyboard.press(hidUsage: Self.keyZ, characters: "z", charactersIgnoringModifiers: "Z",
                                                     modifiers: Self.command | Self.shift)).first)
        #expect(redo.commands == ["redo"])
        #expect(keyboard.release(hidUsage: Self.keyA, modifiers: 0) != .unhandled, "a command key's down gets its up")
    }

    /// Other ⌘ shortcuts are the app's (⌘K palette, ⌘N): left to the responder chain.
    @Test func otherCommandShortcutsStayWithTheApp() {
        var keyboard = BrowserTouchKeyboard()
        #expect(keyboard.press(hidUsage: Self.keyK, characters: "k", charactersIgnoringModifiers: "k", modifiers: Self.command) == .unhandled)
        #expect(keyboard.press(hidUsage: 0x3000, characters: nil, charactersIgnoringModifiers: nil, modifiers: 0) == .unhandled, "unknown usage")
    }

    @Test func modifierKeysGoAloneAndComeUp() throws {
        var keyboard = BrowserTouchKeyboard()
        let shift = try #require(keys(keyboard.press(hidUsage: Self.leftShift, characters: "", charactersIgnoringModifiers: "",
                                                      modifiers: Self.shift)).first)
        #expect(shift == .init(type: .down, vk: 16, code: "ShiftLeft", key: "Shift", text: "", modifiers: Self.shift, commands: []))
        #expect(keyboard.release(hidUsage: Self.leftShift, modifiers: 0)
            == .send(.key(.init(type: .up, vk: 16, code: "ShiftLeft", key: "Shift", text: "", modifiers: 0, commands: []))))
    }

    /// Focus left (keyboard hidden, tab switched): every held key goes up, other keys before modifier keys.
    @Test func losingFocusLetsEveryHeldKeyUp() {
        var keyboard = BrowserTouchKeyboard()
        _ = keyboard.press(hidUsage: Self.leftCommand, characters: "", charactersIgnoringModifiers: "", modifiers: Self.command)
        _ = keyboard.press(hidUsage: Self.left, characters: nil, charactersIgnoringModifiers: nil, modifiers: Self.command)
        let ups = keyboard.focusLost()
        let codes = ups.compactMap { if case .key(let key) = $0, key.type == .up { key.code } else { nil } }
        #expect(codes == ["ArrowLeft", "MetaLeft"])
        #expect(keyboard.focusLost().isEmpty)
        #expect(keyboard.release(hidUsage: Self.left, modifiers: 0) == .unhandled)
    }

    // MARK: Software keyboard

    @Test func typedTextGoesAsText() {
        #expect(BrowserTouchKeyboard.insert("héllo") == [.text("héllo")])
        #expect(BrowserTouchKeyboard.insert("").isEmpty)
    }

    @Test func aTypedNewlineIsReturn() {
        let enterDown = BrowserRemoteInput.key(.init(type: .down, vk: 13, code: "Enter", key: "Enter", text: "\r", modifiers: 0, commands: []))
        let enterUp = BrowserRemoteInput.key(.init(type: .up, vk: 13, code: "Enter", key: "Enter", text: "", modifiers: 0, commands: []))
        #expect(BrowserTouchKeyboard.insert("\n") == [enterDown, enterUp])
        #expect(BrowserTouchKeyboard.insert("a\nb") == [.text("a"), enterDown, enterUp, .text("b")])
    }

    @Test func deleteBackwardIsBackspaceWithItsCommand() {
        #expect(BrowserTouchKeyboard.deleteBackward() == [
            .key(.init(type: .down, vk: 8, code: "Backspace", key: "Backspace", text: "", modifiers: 0, commands: ["deleteBackward"])),
            .key(.init(type: .up, vk: 8, code: "Backspace", key: "Backspace", text: "", modifiers: 0, commands: [])),
        ])
    }

    /// A long paste or dictation goes in chunks the protocol accepts.
    @Test func longTextIsChunked() {
        let text = String(repeating: "x", count: BrowserRemoteInput.maxTextBytes + 5)
        #expect(BrowserTouchKeyboard.insert(text).count == 2)
    }

    /// UIKit sends one `pressesBegan` per physical press: a held key repeats through `repeating()` (the view's timer),
    /// the last pressed key only, as on the Mac; modifier keys never repeat.
    @Test func aHeldKeyRepeatsItsDown() {
        var keyboard = BrowserTouchKeyboard()
        #expect(keyboard.repeating() == nil)
        _ = keyboard.press(hidUsage: Self.backspace, characters: nil, charactersIgnoringModifiers: nil, modifiers: 0)
        #expect(keyboard.repeating() == .key(.init(type: .down, vk: 8, code: "Backspace", key: "Backspace", text: "", modifiers: 0,
                                                   commands: ["deleteBackward"])))
        _ = keyboard.press(hidUsage: Self.keyA, characters: "a", charactersIgnoringModifiers: "a", modifiers: 0)
        #expect(keyboard.repeating() == .key(.init(type: .down, vk: 65, code: "KeyA", key: "a", text: "a", modifiers: 0, commands: [])))
        _ = keyboard.release(hidUsage: Self.keyA, modifiers: 0)
        #expect(keyboard.repeating() == nil, "the repeating key went up; the older one does not resume")

        _ = keyboard.press(hidUsage: Self.leftShift, characters: "", charactersIgnoringModifiers: "", modifiers: Self.shift)
        #expect(keyboard.repeating() == nil, "modifier keys never repeat")
        _ = keyboard.press(hidUsage: Self.keyC, characters: "c", charactersIgnoringModifiers: "c", modifiers: Self.command)
        #expect(keyboard.repeating() == nil, "a clipboard shortcut never repeats")
        _ = keyboard.press(hidUsage: Self.left, characters: nil, charactersIgnoringModifiers: nil, modifiers: 0)
        _ = keyboard.focusLost()
        #expect(keyboard.repeating() == nil)
    }

    /// A hardware key already went as a key: if UIKit also hands the same press to `UIKeyInput`, it is not typed twice.
    @Test func softwareTypingWhileAHardwareKeyIsDownIsDropped() {
        var keyboard = BrowserTouchKeyboard()
        #expect(keyboard.typed("a") == [.text("a")])
        #expect(keyboard.deletedBackward() == BrowserTouchKeyboard.deleteBackward())
        _ = keyboard.press(hidUsage: Self.keyA, characters: "a", charactersIgnoringModifiers: "a", modifiers: 0)
        #expect(keyboard.typed("a").isEmpty)
        #expect(keyboard.deletedBackward().isEmpty)
        _ = keyboard.release(hidUsage: Self.keyA, modifiers: 0)
        _ = keyboard.press(hidUsage: Self.leftShift, characters: "", charactersIgnoringModifiers: "", modifiers: Self.shift)
        #expect(keyboard.typed("A") == [.text("A")], "a held modifier key alone does not drop typing")
    }

    // MARK: Shared table

    @Test func theHIDTableNamesTheSamePhysicalKeysAsTheMacTable() {
        #expect(BrowserRemoteKeyTable.entry(hidUsage: Self.keyA) == BrowserRemoteKeyTable.entry(0))
        #expect(BrowserRemoteKeyTable.entry(hidUsage: 0x27)?.code == "Digit0")
        #expect(BrowserRemoteKeyTable.entry(hidUsage: 0x1E)?.code == "Digit1")
        #expect(BrowserRemoteKeyTable.entry(hidUsage: 0x3A)?.code == "F1")
        #expect(BrowserRemoteKeyTable.entry(hidUsage: 0x45)?.code == "F12")
        #expect(BrowserRemoteKeyTable.entry(hidUsage: 0x62)?.code == "Numpad0")
        #expect(BrowserRemoteKeyTable.entry(hidUsage: 0x61)?.code == "Numpad9")
        #expect(BrowserRemoteKeyTable.entry(hidUsage: Self.leftCommand)?.code == "MetaLeft")
        #expect(BrowserRemoteKeyTable.entry(hidUsage: 0xE7)?.code == "MetaRight")
        #expect(BrowserRemoteKeyTable.entry(hidUsage: 0x2C)?.code == "Space")
        #expect(BrowserRemoteKeyTable.entry(hidUsage: 0x3000) == nil)
        let letters = (0x04...0x1D).compactMap { BrowserRemoteKeyTable.entry(hidUsage: $0)?.code }
        #expect(letters == (65...90).map { "Key\(Character(UnicodeScalar($0)!))" }, "a...z in order")
    }
}
