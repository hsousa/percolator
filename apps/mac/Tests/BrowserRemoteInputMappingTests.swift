import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Testing
@testable import Percolator_Dev

private typealias M = BrowserRemoteInputMapping

private func key(_ input: BrowserRemoteInput?) -> BrowserRemoteInput.Key? {
    if case .key(let key)? = input { key } else { nil }
}

@Suite(.timeLimit(.minutes(1))) struct BrowserRemoteInputMappingTests {
    @Test func modifierBitsUseTheInputOpsOrder() {
        #expect(M.modifiers([]) == 0)
        #expect(M.modifiers(.shift) == 1)
        #expect(M.modifiers(.control) == 2)
        #expect(M.modifiers(.option) == 4)
        #expect(M.modifiers(.command) == 8)
        #expect(M.modifiers([.shift, .control, .option, .command]) == 15)
        #expect(M.modifiers([.capsLock, .function, .numericPad]) == 0, "caps lock / fn / keypad flags ignored")
        #expect(M.modifiers([.capsLock, .option]) == 4)
    }

    @Test func mouseButtonsClicksAndFractions() {
        #expect(M.mouse(.down, button: 0, clicks: 2, at: CGPoint(x: 0.25, y: 0.75), flags: [])
            == .mouse(.init(type: .down, button: .left, x: 0.25, y: 0.75, clicks: 2, modifiers: 0)))
        #expect(M.mouse(.up, button: 1, clicks: 1, at: CGPoint(x: 0.5, y: 0.5), flags: .shift)
            == .mouse(.init(type: .up, button: .right, x: 0.5, y: 0.5, clicks: 1, modifiers: 1)))
        #expect(M.mouse(.down, button: 2, clicks: 1, at: .zero, flags: [])
            == .mouse(.init(type: .down, button: .middle, x: 0, y: 0, clicks: 1, modifiers: 0)))
        // Extra buttons (back/forward) are no page button: nothing to send, never a middle click.
        for extra in [3, 4, 7] { #expect(M.mouse(.down, button: extra, clicks: 1, at: .zero, flags: []) == nil) }
        #expect(M.button(2) == .middle && M.button(M.noButton) == BrowserRemoteInput.Button.none && M.button(3) == nil)
        // Clicks pinned 1...3 for edges, 0 for moves; drags = a move with the held button.
        #expect(M.mouse(.down, button: 0, clicks: 7, at: .zero, flags: []) == .mouse(.init(type: .down, button: .left, x: 0, y: 0, clicks: 3, modifiers: 0)))
        #expect(M.mouse(.down, button: 0, clicks: 0, at: .zero, flags: []) == .mouse(.init(type: .down, button: .left, x: 0, y: 0, clicks: 1, modifiers: 0)))
        #expect(M.mouse(.move, button: 0, clicks: 2, at: .zero, flags: []) == .mouse(.init(type: .move, button: .left, x: 0, y: 0, clicks: 0, modifiers: 0)))
        #expect(M.mouse(.move, button: M.noButton, clicks: 0, at: .zero, flags: []) == .mouse(.init(type: .move, button: .none, x: 0, y: 0, clicks: 0, modifiers: 0)))
        // Fractions pinned (and non-finite -> 0): the daemon's validation then never refuses them.
        #expect(M.mouse(.move, button: M.noButton, clicks: 0, at: CGPoint(x: 1.5, y: -2), flags: [])
            == .mouse(.init(type: .move, button: .none, x: 1, y: 0, clicks: 0, modifiers: 0)))
        #expect(M.mouse(.move, button: M.noButton, clicks: 0, at: CGPoint(x: CGFloat.nan, y: 0.5), flags: [])
            == .mouse(.init(type: .move, button: .none, x: 0, y: 0.5, clicks: 0, modifiers: 0)))
        for input in [M.mouse(.down, button: 0, clicks: 9, at: CGPoint(x: 3, y: 3), flags: .command),
                      M.mouse(.move, button: M.noButton, clicks: 5, at: .zero, flags: [])] {
            #expect((try? input?.validated()) != nil)
        }
    }

    @Test func wheelFlipsToTheCDPSignAndClamps() {
        #expect(M.wheel(at: CGPoint(x: 0.5, y: 0.5), delta: CGSize(width: 0, height: 0.1), flags: [])
            == .wheel(.init(x: 0.5, y: 0.5, dx: -0, dy: -0.1, modifiers: 0)))
        #expect(M.wheel(at: .zero, delta: CGSize(width: -0.2, height: 0), flags: .shift)
            == .wheel(.init(x: 0, y: 0, dx: 0.2, dy: -0, modifiers: 1)))
        #expect(M.wheel(at: .zero, delta: CGSize(width: 0, height: -500), flags: []) == .wheel(.init(x: 0, y: 0, dx: -0, dy: 10, modifiers: 0)))
        #expect(M.wheel(at: .zero, delta: .zero, flags: []) == nil, "an empty wheel (stationary phase) sends nothing")
        #expect(M.wheel(at: .zero, delta: CGSize(width: CGFloat.nan, height: 1), flags: []) == nil)
    }

    @Test func printableAndNamedKeys() {
        #expect(M.key(down: true, keyCode: 0, characters: "a", charactersIgnoringModifiers: "a", flags: [])
            == .key(.init(type: .down, vk: 65, code: "KeyA", key: "a", text: "a", modifiers: 0, commands: [])))
        #expect(M.key(down: true, keyCode: 0, characters: "A", charactersIgnoringModifiers: "A", flags: .shift)
            == .key(.init(type: .down, vk: 65, code: "KeyA", key: "A", text: "A", modifiers: 1, commands: [])))
        #expect(M.key(down: true, keyCode: 123, characters: "\u{F702}", charactersIgnoringModifiers: "\u{F702}", flags: [])
            == .key(.init(type: .down, vk: 37, code: "ArrowLeft", key: "ArrowLeft", text: "", modifiers: 0, commands: [])))
        #expect(M.key(down: true, keyCode: 36, characters: "\r", charactersIgnoringModifiers: "\r", flags: [])
            == .key(.init(type: .down, vk: 13, code: "Enter", key: "Enter", text: "\r", modifiers: 0, commands: [])))
        #expect(key(M.key(down: true, keyCode: 51, characters: "\u{7F}", charactersIgnoringModifiers: "\u{7F}", flags: []))?.code == "Backspace")
        #expect(key(M.key(down: true, keyCode: 53, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", flags: []))?.text == "")
        #expect(key(M.key(down: true, keyCode: 49, characters: " ", charactersIgnoringModifiers: " ", flags: []))
            == .init(type: .down, vk: 32, code: "Space", key: " ", text: " ", modifiers: 0, commands: []))
        #expect(key(M.key(down: true, keyCode: 122, characters: "\u{F704}", charactersIgnoringModifiers: "\u{F704}", flags: []))
            == .init(type: .down, vk: 112, code: "F1", key: "F1", text: "", modifiers: 0, commands: []))
        // Up carries no text; ⌘/⌃ shortcuts type nothing; option's character is the key.
        #expect(key(M.key(down: false, keyCode: 0, characters: "a", charactersIgnoringModifiers: "a", flags: []))?.text == "")
        #expect(key(M.key(down: true, keyCode: 0, characters: "a", charactersIgnoringModifiers: "a", flags: .control))?.text == "")
        let option = key(M.key(down: true, keyCode: 0, characters: "å", charactersIgnoringModifiers: "a", flags: .option))
        #expect(option?.key == "å" && option?.text == "å" && option?.modifiers == 4)
        // A dead key produces no character.
        #expect(key(M.key(down: true, keyCode: 14, characters: "", charactersIgnoringModifiers: "e", flags: .option))?.key == "e")
        #expect(key(M.key(down: true, keyCode: 14, characters: "", charactersIgnoringModifiers: "", flags: .option))?.key == "Dead")
    }

    @Test func unmappedKeysAreNil() {
        for code: UInt16 in [56, 58, 55, 59, 63, 0x7F, 200] {
            #expect(M.key(down: true, keyCode: code, characters: "", charactersIgnoringModifiers: "", flags: []) == nil)
        }
    }

    /// #545: a modifier key's `flagsChanged` as its key alone, down while its flag is set (the local rule of #373: one ⇧
    /// let go while the other is held is another down; Caps Lock is down while on). Left and right apart.
    @Test func modifierKeysAloneGoDownWhileTheirFlagIsSet() throws {
        let rows: [(code: UInt16, flag: NSEvent.ModifierFlags, vk: Int, dom: String, name: String, bit: Int)] = [
            (0x38, .shift, 16, "ShiftLeft", "Shift", 1), (0x3C, .shift, 16, "ShiftRight", "Shift", 1),
            (0x3B, .control, 17, "ControlLeft", "Control", 2), (0x3E, .control, 17, "ControlRight", "Control", 2),
            (0x3A, .option, 18, "AltLeft", "Alt", 4), (0x3D, .option, 18, "AltRight", "Alt", 4),
            (0x37, .command, 91, "MetaLeft", "Meta", 8), (0x36, .command, 93, "MetaRight", "Meta", 8),
            (0x39, .capsLock, 20, "CapsLock", "CapsLock", 0),
        ]
        for row in rows {
            let down = try #require(M.modifierKey(keyCode: row.code, flags: row.flag))
            #expect(down == .key(.init(type: .down, vk: row.vk, code: row.dom, key: row.name, text: "", modifiers: row.bit, commands: [])))
            let up = try #require(M.modifierKey(keyCode: row.code, flags: []))
            #expect(up == .key(.init(type: .up, vk: row.vk, code: row.dom, key: row.name, text: "", modifiers: 0, commands: [])))
            #expect((try? down.validated()) == down && (try? up.validated()) == up, "\(row.dom) passes the daemon")
            #expect(M.key(down: true, keyCode: row.code, characters: "", charactersIgnoringModifiers: "", flags: row.flag) == nil,
                    "never a keyDown")
        }
        #expect(key(M.modifierKey(keyCode: 0x38, flags: .shift))?.type == .down, "left ⇧ let go, right still held: down again")
        #expect(key(M.modifierKey(keyCode: 0x37, flags: [.shift, .command]))?.modifiers == 9, "other held modifiers ride along")
        #expect(key(M.modifierKey(keyCode: 0x39, flags: [.capsLock, .option]))?.modifiers == 4)
        #expect(M.modifierKey(keyCode: 0x3F, flags: .function) == nil, "Fn")
        #expect(M.modifierKey(keyCode: 0, flags: .shift) == nil, "not a modifier key")
    }

    @Test func everyMappedKeyPassesTheDaemonsValidation() {
        for code in UInt16(0)...UInt16(127) {
            guard let input = M.key(down: true, keyCode: code, characters: "x", charactersIgnoringModifiers: "x", flags: []) else { continue }
            #expect((try? input.validated()) != nil, "key code \(code)")
        }
        // A long produced string (an input method's palette) is not key text: the key goes without it.
        let long = String(repeating: "é", count: 20)
        #expect(key(M.key(down: true, keyCode: 0, characters: long, charactersIgnoringModifiers: "a", flags: []))?.text == "")
    }

    @Test func clipboardKeysAreNeverKeys() {
        #expect(M.clipboardAction(charactersIgnoringModifiers: "c", flags: .command) == .copy)
        #expect(M.clipboardAction(charactersIgnoringModifiers: "x", flags: .command) == .cut)
        #expect(M.clipboardAction(charactersIgnoringModifiers: "v", flags: .command) == .paste)
        #expect(M.clipboardAction(charactersIgnoringModifiers: "V", flags: [.command, .shift]) == .paste)
        #expect(M.clipboardAction(charactersIgnoringModifiers: "v", flags: [.command, .capsLock]) == .paste)
        #expect(M.clipboardAction(charactersIgnoringModifiers: "c", flags: []) == nil)
        #expect(M.clipboardAction(charactersIgnoringModifiers: "c", flags: [.command, .option]) == nil)
        #expect(M.clipboardAction(charactersIgnoringModifiers: "c", flags: .control) == nil)
        #expect(M.clipboardAction(charactersIgnoringModifiers: nil, flags: .command) == nil)
        #expect(M.clipboardAction(charactersIgnoringModifiers: "cv", flags: .command) == nil)
        for chars in ["c", "x", "v"] { #expect(M.commands(charactersIgnoringModifiers: chars, flags: .command).isEmpty) }
    }

    /// Shortcuts follow the character, not the key code: on Dvorak ⌘C is the QWERTY "I" key (code 34) and the key at
    /// code 8 types "j"; on AZERTY ⌘A is the QWERTY "Q" key (12) and ⌘Z the "W" key (13).
    @Test func shortcutsMatchTheCharacterOnOtherLayouts() throws {
        #expect(M.clipboardAction(charactersIgnoringModifiers: "j", flags: .command) == nil, "Dvorak: code 8 types j")
        #expect(M.commands(charactersIgnoringModifiers: "q", flags: .command) == [], "AZERTY: code 0 types q")
        #expect(M.commands(charactersIgnoringModifiers: "a", flags: .command) == ["selectAll"])
        let undo = try #require(key(M.commandKey(keyCode: 13, charactersIgnoringModifiers: "z", flags: .command)))
        #expect(undo.commands == ["undo"] && undo.code == "KeyW" && undo.key == "z", "the physical key goes with the command")
        #expect(M.commandKey(keyCode: 6, charactersIgnoringModifiers: "w", flags: .command) == nil, "AZERTY: code 6 types w")
    }

    @Test func editingCommands() throws {
        #expect(M.commands(charactersIgnoringModifiers: "a", flags: .command) == ["selectAll"])
        #expect(M.commands(charactersIgnoringModifiers: "z", flags: .command) == ["undo"])
        #expect(M.commands(charactersIgnoringModifiers: "Z", flags: [.command, .shift]) == ["redo"])
        #expect(M.commands(charactersIgnoringModifiers: "a", flags: []) == [])
        #expect(M.commands(charactersIgnoringModifiers: "a", flags: [.command, .option]) == [])
        #expect(M.commands(charactersIgnoringModifiers: "w", flags: .command) == [])
        let selectAll = try #require(key(M.commandKey(keyCode: 0, charactersIgnoringModifiers: "a", flags: .command)))
        #expect(selectAll == .init(type: .down, vk: 65, code: "KeyA", key: "a", text: "", modifiers: 8, commands: ["selectAll"]))
        #expect((try? BrowserRemoteInput.key(selectAll).validated()) != nil)
        #expect(M.commandKey(keyCode: 1, charactersIgnoringModifiers: "s", flags: .command) == nil)
        #expect(M.up(of: selectAll, flags: .command) == .key(.init(type: .up, vk: 65, code: "KeyA", key: "a", text: "", modifiers: 8, commands: [])))
    }

    @Test func selectorsMapToAllowedCommandNames() {
        for (selector, name) in [("moveToLeftEndOfLine:", "moveToLeftEndOfLine"), ("deleteToBeginningOfLine:", "deleteToBeginningOfLine"),
                                 ("moveRightAndModifySelection:", "moveRightAndModifySelection"), ("deleteBackward:", "deleteBackward"),
                                 ("scrollToEndOfDocument:", "scrollToEndOfDocument"), ("selectAll:", "selectAll")] {
            #expect(M.command(forSelector: selector) == name, "\(selector)")
        }
        // clipboard, kill ring, text insertion (bare Tab/Return do the right thing), unknown, malformed: nil.
        for selector in ["copy:", "cut:", "paste:", "pasteAsPlainText:", "yank:", "insertTab:", "insertBacktab:", "insertNewline:",
                         "insertText:", "noop:", "cancelOperation:", "transpose:", "MoveLeft:", "moveLeft::", "moveLeft", ":", "",
                         "moveLeft:withObject:", "moveLeft,moveRight:"] {
            #expect(M.command(forSelector: selector) == nil, "\(selector)")
        }
        // ⌘ with an editing key reaches the page (as its command); other ⌘-keys stay the app's.
        for code: UInt16 in [123, 124, 125, 126, 51, 117, 115, 119, 116, 121] {
            #expect(M.keyReachesPage(keyCode: code, flags: [.command, .shift]), "\(code)")
        }
        for code: UInt16 in [13, 0, 36, 48, 53, 49] { #expect(!M.keyReachesPage(keyCode: code, flags: .command), "\(code)") }
        #expect(M.keyReachesPage(keyCode: 13, flags: []) && M.keyReachesPage(keyCode: 0, flags: .option))
    }

    @Test func pasteChunksStayUnderTheTextLimitWithoutCuttingCharacters() {
        #expect(M.pasteChunks("") == [])
        #expect(M.pasteChunks("hello") == ["hello"])
        let huge = String(repeating: "ab👩‍👩‍👧é", count: 5000)
        let chunks = M.pasteChunks(huge)
        #expect(chunks.count > 1)
        #expect(chunks.allSatisfy { $0.utf8.count <= BrowserRemoteInput.maxTextBytes && !$0.isEmpty })
        #expect(chunks.joined() == huge)
        #expect(chunks.allSatisfy { (try? BrowserRemoteInput.text($0).validated()) != nil })
        // Over the total cap the rest is cut at a character boundary.
        let capped = M.pasteChunks(huge, chunkBytes: 100, totalBytes: 250)
        #expect(capped.joined().utf8.count <= 250)
        #expect(huge.hasPrefix(capped.joined()))
        #expect(M.pasteChunks(String(repeating: "x", count: M.maxPasteBytes + 10)).joined().utf8.count == M.maxPasteBytes)
        // Line endings survive.
        #expect(M.pasteChunks("a\r\nb\nc").joined() == "a\r\nb\nc")
    }

    @Test func truncationKeepsWholeCharacters() {
        #expect(M.truncated("héllo", maxBytes: 2) == "h")
        #expect(M.truncated("héllo", maxBytes: 3) == "hé")
        #expect(M.truncated("abc", maxBytes: 10) == "abc")
        #expect(M.truncated("👩‍👩‍👧", maxBytes: 5) == "")
    }
}

@Suite(.timeLimit(.minutes(1))) struct BrowserRemoteTextStateTests {
    private let aDown = M.key(down: true, keyCode: 0, characters: "a", charactersIgnoringModifiers: "a", flags: [])

    @Test func aPlainKeyGoesAsOneKeyCarryingItsText() {
        var state = BrowserRemoteTextState()
        state.beginKey()
        #expect(state.insert("a").isEmpty, "rides on the key")
        #expect(state.endKey(keyCode: 0, key: aDown)
            == [.key(.init(type: .down, vk: 65, code: "KeyA", key: "a", text: "a", modifiers: 0, commands: []))])
        #expect(state.keyUp(keyCode: 0, flags: []) == .key(.init(type: .up, vk: 65, code: "KeyA", key: "a", text: "", modifiers: 0, commands: [])))
        #expect(state.keyUp(keyCode: 0, flags: []) == nil, "one up per down")
    }

    @Test func aCommandKeyGoesWithoutText() {
        var state = BrowserRemoteTextState()
        state.beginKey()  // moveLeft: via doCommand, no insertion
        let left = M.key(down: true, keyCode: 123, characters: "\u{F702}", charactersIgnoringModifiers: "\u{F702}", flags: [])
        #expect(state.endKey(keyCode: 123, key: left) == [left!])
        state.beginKey()  // insertNewline: keeps Return's "\r"
        let enter = M.key(down: true, keyCode: 36, characters: "\r", charactersIgnoringModifiers: "\r", flags: [])
        #expect(key(state.endKey(keyCode: 36, key: enter).first)?.text == "\r")
        // A printable key the input context didn't insert (no text input there) goes without text.
        state.beginKey()
        #expect(key(state.endKey(keyCode: 0, key: aDown).first)?.text == "")
    }

    @Test func imeCompositionUpdatesCommitsAndSendsNoKeys() {
        var state = BrowserRemoteTextState()
        state.beginKey()
        #expect(state.setMarked("か", selected: NSRange(location: 1, length: 0)) == [.compose(.init(text: "か", start: 1, end: 1))])
        #expect(state.hasMarkedText && state.markedRange == NSRange(location: 0, length: 1))
        #expect(state.selectedRange == NSRange(location: 1, length: 0))
        #expect(state.endKey(keyCode: 40, key: M.key(down: true, keyCode: 40, characters: "k", charactersIgnoringModifiers: "k", flags: [])) == [])
        #expect(state.keyUp(keyCode: 40, flags: []) == nil, "the IME took the key: no up either")
        state.beginKey()
        #expect(state.setMarked("漢字", selected: NSRange(location: 0, length: 2)) == [.compose(.init(text: "漢字", start: 0, end: 2))])
        #expect(state.endKey(keyCode: 49, key: nil) == [])
        state.beginKey()  // Return commits
        #expect(state.insert("漢字") == [.text("漢字")])
        #expect(!state.hasMarkedText && state.markedRange.location == NSNotFound)
        #expect(state.endKey(keyCode: 36, key: M.key(down: true, keyCode: 36, characters: "\r", charactersIgnoringModifiers: "\r", flags: [])) == [])
        // The next key is plain again.
        state.beginKey()
        _ = state.insert("a")
        #expect(state.endKey(keyCode: 0, key: aDown).count == 1)
    }

    @Test func cancellingACompositionSendsAnEmptyCompose() {
        var state = BrowserRemoteTextState()
        state.beginKey()
        _ = state.setMarked("ni", selected: NSRange(location: 2, length: 0))
        _ = state.endKey(keyCode: 45, key: nil)
        state.beginKey()  // Escape: the IME clears its marked text
        #expect(state.setMarked("", selected: NSRange(location: 0, length: 0)) == [BrowserRemoteTextState.cancelCompose])
        #expect(state.endKey(keyCode: 53, key: nil) == [])
        #expect(!state.hasMarkedText)
        #expect(state.setMarked("", selected: NSRange(location: 0, length: 0)) == [], "nothing to cancel")
    }

    @Test func unmarkCommitsWhatShows() {
        var state = BrowserRemoteTextState()
        _ = state.setMarked("ni", selected: NSRange(location: 2, length: 0))
        #expect(state.unmark() == [.text("ni")])
        #expect(state.unmark() == [])
    }

    @Test func aDeadKeyComposesThenCommits() {
        var state = BrowserRemoteTextState()
        let optionE = M.key(down: true, keyCode: 14, characters: "", charactersIgnoringModifiers: "e", flags: .option)
        state.beginKey()
        #expect(state.setMarked("´", selected: NSRange(location: 1, length: 0)) == [.compose(.init(text: "´", start: 1, end: 1))])
        #expect(state.endKey(keyCode: 14, key: optionE) == [])
        #expect(state.keyUp(keyCode: 14, flags: .option) == nil)
        state.beginKey()
        #expect(state.insert("é") == [.text("é")])
        #expect(state.endKey(keyCode: 14, key: M.key(down: true, keyCode: 14, characters: "e", charactersIgnoringModifiers: "e", flags: [])) == [])
        #expect(state.keyUp(keyCode: 14, flags: []) == nil)
    }

    @Test func composeOffsetsAndLengthAreClamped() throws {
        var state = BrowserRemoteTextState()
        #expect(state.setMarked("ab", selected: NSRange(location: 5, length: 9)) == [.compose(.init(text: "ab", start: 2, end: 2))])
        #expect(state.setMarked("ab", selected: NSRange(location: NSNotFound, length: 0)) == [.compose(.init(text: "ab", start: 2, end: 2))])
        let huge = String(repeating: "字", count: 4000)
        let out = state.setMarked(huge, selected: NSRange(location: 3999, length: 1))
        guard case .compose(let compose)? = out.first else { Issue.record("no compose"); return }
        #expect(compose.text.utf8.count <= BrowserRemoteInput.maxComposeBytes)
        #expect(compose.end <= compose.text.utf16.count && compose.start <= compose.end)
        #expect((try? out[0].validated()) != nil)
    }

    @Test func textOutsideAKeyPressGoesAsText() {
        var state = BrowserRemoteTextState()
        #expect(state.insert("🙂") == [.text("🙂")])
        #expect(state.insert("") == [])
    }

    @Test func aLongInsertionRidesAsTextAfterTheKey() {
        var state = BrowserRemoteTextState()
        state.beginKey()
        let long = String(repeating: "é", count: 20)
        _ = state.insert(long)
        let out = state.endKey(keyCode: 0, key: aDown)
        #expect(out.count == 2)
        #expect(key(out.first)?.text == "")
        #expect(out.last == .text(long))
    }

    /// Task 9b: AppKit's selectors during a key ride on its down as CDP `commands` (measured: ⌘-arrows, ⌘⌫ edit nothing
    /// bare); unknown, clipboard and insertion selectors dropped, duplicates once, at most `maxCommands`.
    @Test func editingSelectorsRideOnTheKeyAsCommands() throws {
        var state = BrowserRemoteTextState()
        let cmdLeft = M.key(down: true, keyCode: 123, characters: "\u{F702}", charactersIgnoringModifiers: "\u{F702}", flags: .command)
        state.beginKey()
        state.command("moveToLeftEndOfLine:")
        let out = state.endKey(keyCode: 123, key: cmdLeft)
        #expect(out == [.key(.init(type: .down, vk: 37, code: "ArrowLeft", key: "ArrowLeft", text: "", modifiers: 8,
                                    commands: ["moveToLeftEndOfLine"]))])
        #expect((try? out[0].validated()) != nil)
        // AppKit sends no keyUp for a ⌘-chord: the surface asks for this up itself right after the down (it carries none).
        #expect(key(state.keyUp(keyCode: 123, flags: .command))?.commands == [], "the up carries none")
        #expect(state.keyUp(keyCode: 123, flags: .command) == nil, "a late real up finds no held key")
        // Several selectors (a custom key binding), unknown/clipboard/insertion dropped, a repeat once.
        state.beginKey()
        for selector in ["moveWordForward:", "paste:", "insertTab:", "deleteWordBackward:", "noop:", "moveWordForward:", "frobnicate:", "copy:"] {
            state.command(selector)
        }
        let combo = try #require(key(state.endKey(keyCode: 51, key: M.key(down: true, keyCode: 51, characters: "\u{7F}",
                                                                           charactersIgnoringModifiers: "\u{7F}", flags: .option)).first))
        #expect(combo.commands == ["moveWordForward", "deleteWordBackward"])
        // Bounded: more distinct allowed selectors than maxCommands keep the first ones.
        state.beginKey()
        let many = ["moveLeft:", "moveRight:", "moveUp:", "moveDown:", "deleteBackward:", "deleteForward:", "pageUp:", "pageDown:", "scrollLineUp:"]
        for selector in many { state.command(selector) }
        let bounded = try #require(key(state.endKey(keyCode: 123, key: cmdLeft).first))
        #expect(bounded.commands == many.prefix(BrowserRemoteInput.maxCommands).map { String($0.dropLast()) })
        #expect((try? BrowserRemoteInput.key(bounded).validated()) != nil)
        // The next key starts clean.
        state.beginKey()
        #expect(key(state.endKey(keyCode: 123, key: cmdLeft).first)?.commands == [])
    }

    @Test func commandsOutsideAKeyOrWhileComposingAreDropped() {
        var state = BrowserRemoteTextState()
        state.command("deleteBackward:")  // no key press: nothing to ride on
        state.beginKey()
        #expect(key(state.endKey(keyCode: 51, key: M.key(down: true, keyCode: 51, characters: "\u{7F}", charactersIgnoringModifiers: "\u{7F}",
                                                        flags: [])).first)?.commands == [])
        // Composing: the IME's key, no key event at all (so no commands either).
        state.beginKey()
        _ = state.setMarked("ni", selected: NSRange(location: 2, length: 0))
        state.command("moveLeft:")
        #expect(state.endKey(keyCode: 123, key: M.key(down: true, keyCode: 123, characters: "", charactersIgnoringModifiers: "", flags: [])) == [])
        state.beginKey()  // still composing at begin: an arrow inside the composition
        state.command("moveRight:")
        #expect(state.endKey(keyCode: 124, key: M.key(down: true, keyCode: 124, characters: "", charactersIgnoringModifiers: "", flags: [])) == [])
    }

    @Test func focusLossReleasesHeldKeysAndCancelsTheComposition() throws {
        var state = BrowserRemoteTextState()
        state.beginKey()
        _ = state.insert("a")
        _ = state.endKey(keyCode: 0, key: aDown)
        state.sentDown(M.key(down: true, keyCode: 123, characters: "", charactersIgnoringModifiers: "", flags: [])!, keyCode: 123)
        _ = state.setMarked("ni", selected: NSRange(location: 2, length: 0))
        let out = state.focusLost()
        try #require(out.count == 3)
        #expect(key(out[0])?.type == .up && key(out[0])?.code == "KeyA")
        #expect(key(out[1])?.type == .up && key(out[1])?.code == "ArrowLeft")
        #expect(out[2] == BrowserRemoteTextState.cancelCompose)
        #expect(state.focusLost().isEmpty && !state.hasMarkedText && state.downKeys.isEmpty)
    }

    /// #545: modifier keys are held from their down to their up; focus loss lets go of the other keys first (with the
    /// held modifiers' bits), then each modifier, highest bit first (Caps Lock 16 first, as `BrowserTabModel.modifierUps`),
    /// each up clearing its own bit.
    @Test func modifierKeysAreHeldUntilTheirUpOrFocusLoss() {
        var state = BrowserRemoteTextState()
        #expect(key(state.modifier(keyCode: 0x38, flags: .shift)) == .init(type: .down, vk: 16, code: "ShiftLeft", key: "Shift",
                                                                              text: "", modifiers: 1, commands: []))
        _ = state.modifier(keyCode: 0x37, flags: [.shift, .command])
        _ = state.modifier(keyCode: 0x39, flags: [.shift, .command, .capsLock])
        let commandUp = key(state.modifier(keyCode: 0x37, flags: [.shift, .capsLock]))
        #expect(commandUp?.type == .up && commandUp?.code == "MetaLeft" && commandUp?.modifiers == 1)
        _ = state.modifier(keyCode: 0x3A, flags: [.shift, .option, .capsLock])
        state.sentDown(aDown!, keyCode: 0)
        #expect(state.downKeys.keys.sorted() == [0, 0x38, 0x39, 0x3A])
        let out = state.focusLost().map(key)
        #expect(out.map { $0?.code } == ["KeyA", "CapsLock", "AltLeft", "ShiftLeft"])
        #expect(out.map { $0?.modifiers } == [5, 5, 1, 0])
        #expect(out.allSatisfy { $0?.type == .up && $0?.text == "" })
        #expect(state.downKeys.isEmpty && state.focusLost().isEmpty)

        // An up whose down this view never sent (pressed before focus) still goes: the page may hold it.
        var fresh = BrowserRemoteTextState()
        #expect(key(fresh.modifier(keyCode: 0x3C, flags: []))?.type == .up)
        #expect(fresh.modifier(keyCode: 0x3F, flags: .function) == nil && fresh.downKeys.isEmpty)
        // Caps Lock turned off is its up.
        _ = fresh.modifier(keyCode: 0x39, flags: .capsLock)
        #expect(key(fresh.modifier(keyCode: 0x39, flags: []))?.type == .up && fresh.downKeys.isEmpty)
    }

    @Test func cancellingTheCompositionKeepsHeldKeys() {
        var state = BrowserRemoteTextState()
        #expect(state.cancelComposition().isEmpty, "nothing composing: nothing to cancel")
        state.sentDown(M.key(down: true, keyCode: 123, characters: "", charactersIgnoringModifiers: "", flags: [])!, keyCode: 123)
        _ = state.setMarked("ni", selected: NSRange(location: 2, length: 0))
        #expect(state.cancelComposition() == [BrowserRemoteTextState.cancelCompose])
        #expect(!state.hasMarkedText && state.markedRange.location == NSNotFound)
        #expect(state.downKeys.keys.sorted() == [123], "the held key still gets its up")
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserRemoteSurfaceViewTests {
    private final class Recorder {
        var sent: [BrowserRemoteInput] = []
        var copies: [Bool] = []
        var selection: String? = "picked"
    }

    private func makeSurface(_ recorder: Recorder, pasteboard: NSPasteboard = NSPasteboard(name: .init("test-\(UUID())")))
        -> (BrowserRemoteSurfaceView, NSWindow) {
        let viewport = BrowserRemoteViewport()
        viewport.mapping.videoSize = CGSize(width: 1600, height: 900)
        let surface = BrowserRemoteSurfaceView(
            viewport: viewport,
            actions: .init(send: { recorder.sent.append($0) }, copySelection: { cut in
                recorder.copies.append(cut)
                return recorder.selection
            }),
            pasteboard: pasteboard)
        // A `TestWindow`: the keys these tests send that the surface passes on end there, not in a menu's `NSBeep` (#883).
        let window = TestWindow(size: NSSize(width: 1000, height: 1000))
        window.contentView = surface
        surface.frame = NSRect(x: 0, y: 0, width: 1000, height: 1000)
        return (surface, window)
    }

    /// A window point for a top-left view point (the content view fills the window).
    private func mouse(_ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: NSPoint(x: point.x, y: 1000 - point.y), modifierFlags: flags, timestamp: 0,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }

    /// #374: back (3) / forward (4) go to `onHistory` on the up, never to the page; other extra buttons do nothing;
    /// without `onHistory` (inspector) nothing happens.
    @Test func mouseBackAndForwardButtonsStepHistory() throws {
        let recorder = Recorder()
        let (surface, _) = makeSurface(recorder)
        var steps: [BrowserHistoryStep] = []
        var focused = 0
        surface.onHistory = { steps.append($0) }
        surface.onFocus = { focused += 1 }
        for button: UInt32 in [3, 4] {
            surface.otherMouseDown(with: try otherMouseEvent(.otherMouseDown, button: button))
            #expect(focused == 0 && surface.window?.firstResponder !== surface, "back/forward take no focus (as the local view)")
        }
        steps = []
        for button: UInt32 in [3, 4, 5] {
            let before = steps.count
            surface.otherMouseDown(with: try otherMouseEvent(.otherMouseDown, button: button))
            surface.otherMouseDragged(with: try otherMouseEvent(.otherMouseDragged, button: button))
            #expect(steps.count == before, "nothing before the up (button \(button))")
            surface.otherMouseUp(with: try otherMouseEvent(.otherMouseUp, button: button))
        }
        #expect(steps == [.back, .forward])
        #expect(recorder.sent.isEmpty && surface.heldButton == nil, "\(recorder.sent)")
        surface.navigationSwipe(deltaX: 1)
        surface.navigationSwipe(deltaX: -1)
        #expect(steps == [.back, .forward, .back, .forward])
        surface.onHistory = nil
        surface.otherMouseUp(with: try otherMouseEvent(.otherMouseUp, button: 4))
        surface.navigationSwipe(deltaX: -1)
        #expect(steps == [.back, .forward, .back, .forward])
    }

    @Test func theViewSizeReachesTheMapping() {
        let (surface, _) = makeSurface(Recorder())
        #expect(surface.viewport.mapping.viewSize == CGSize(width: 1000, height: 1000))
        surface.setFrameSize(NSSize(width: 0, height: 0))
        #expect(surface.viewport.mapping.viewSize == .zero)
    }

    @Test func clicksInsideTheVideoGoAsFractionsAndTheLetterboxIsIgnored() throws {
        let recorder = Recorder()
        let (surface, window) = makeSurface(recorder)
        surface.mouseDown(with: mouse(.leftMouseDown, at: CGPoint(x: 500, y: 100), in: window))
        surface.mouseUp(with: mouse(.leftMouseUp, at: CGPoint(x: 500, y: 100), in: window))
        #expect(recorder.sent.isEmpty, "a click in the letterbox is no page click")
        surface.mouseDown(with: mouse(.leftMouseDown, at: CGPoint(x: 250, y: 500), in: window, clicks: 2))
        #expect(surface.heldButton == 0)
        // Dragged out of the video: pinned to its edge; released there.
        surface.mouseDragged(with: mouse(.leftMouseDragged, at: CGPoint(x: 250, y: 10), in: window))
        surface.mouseUp(with: mouse(.leftMouseUp, at: CGPoint(x: 250, y: 10), in: window, clicks: 2))
        try #require(recorder.sent.count == 3)
        guard case .mouse(let down) = recorder.sent[0], case .mouse(let drag) = recorder.sent[1], case .mouse(let up) = recorder.sent[2] else {
            Issue.record("not mouse inputs: \(recorder.sent)")
            return
        }
        #expect(down.type == .down && down.button == .left && down.clicks == 2 && abs(down.x - 0.25) < 1e-9 && abs(down.y - 0.5) < 1e-9)
        #expect(drag.type == .move && drag.button == .left && drag.clicks == 0 && drag.y == 0)
        #expect(up.type == .up && up.button == .left && up.y == 0)
        #expect(surface.heldButton == nil)
    }

    @Test func aZeroSizeViewSendsNoMouse() {
        let recorder = Recorder()
        let (surface, window) = makeSurface(recorder)
        surface.setFrameSize(.zero)
        surface.mouseDown(with: mouse(.leftMouseDown, at: CGPoint(x: 0, y: 0), in: window))
        #expect(recorder.sent.isEmpty)
    }

    @Test func pinchZoomsTheVideoNotThePage() {
        let recorder = Recorder()
        let (surface, _) = makeSurface(recorder)
        surface.viewport.mapping.magnify(by: 2, at: CGPoint(x: 500, y: 500))
        #expect(surface.viewport.mapping.zoom == 2)
        #expect(recorder.sent.isEmpty)
    }

    @Test func pasteSendsThisMacsTextInChunks() {
        let recorder = Recorder()
        let pasteboard = NSPasteboard(name: .init("test-\(UUID())"))
        let (surface, _) = makeSurface(recorder, pasteboard: pasteboard)
        pasteboard.clearContents()
        let big = String(repeating: "x", count: BrowserRemoteInput.maxTextBytes + 5)
        pasteboard.setString(big, forType: .string)
        #expect(surface.handleShortcut(keyCode: 9, charactersIgnoringModifiers: "v", flags: .command))
        #expect(recorder.sent == [.text(String(repeating: "x", count: BrowserRemoteInput.maxTextBytes)), .text("xxxxx")])
        // An empty or non-string pasteboard sends nothing.
        pasteboard.clearContents()
        recorder.sent = []
        surface.paste(nil)
        #expect(recorder.sent.isEmpty)
        pasteboard.releaseGlobally()
    }

    private func keyEvent(_ keyCode: UInt16, _ chars: String, flags: NSEvent.ModifierFlags = [], in window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                         context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: keyCode)!
    }

    /// Task 9b: real key events through the input context: AppKit's key bindings name the command, which rides on the
    /// key down; ⌘-arrows and ⌘⌫ now reach the page; Tab stays bare (insertTab dropped); ⌘W stays the app's.
    @Test func editingKeysCarryAppKitsCommands() throws {
        let recorder = Recorder()
        let (surface, window) = makeSurface(recorder)
        window.makeFirstResponder(surface)
        let rows: [(UInt16, String, NSEvent.ModifierFlags, [String])] = [
            (123, "\u{F702}", .command, ["moveToLeftEndOfLine"]),
            (124, "\u{F703}", [.command, .shift], ["moveToRightEndOfLineAndModifySelection"]),
            (126, "\u{F700}", .command, ["moveToBeginningOfDocument"]),
            (51, "\u{7F}", .command, ["deleteToBeginningOfLine"]),
            (51, "\u{7F}", [], ["deleteBackward"]),
            (123, "\u{F702}", .option, ["moveWordLeft"]),
            (48, "\t", [], []),
        ]
        for (code, chars, flags, commands) in rows {
            recorder.sent = []
            surface.keyDown(with: keyEvent(code, chars, flags: flags, in: window))
            let down = try #require(key(recorder.sent.first), "key \(code) \(flags) sent nothing")
            #expect(down.type == .down && down.commands == commands, "key \(code) \(flags): \(down.commands)")
            #expect((try? BrowserRemoteInput.key(down).validated()) != nil)
        }
        recorder.sent = []
        surface.keyDown(with: keyEvent(13, "w", flags: .command, in: window))
        #expect(recorder.sent.isEmpty, "⌘W stays the app's")
    }

    /// Real AppKit: a ⌘-chord's keyDown comes with no keyUp. Each ⌘ editing key goes down and up at once; a late real up
    /// sends nothing; nothing is held afterwards (focus loss releases nothing).
    @Test func commandEditingKeysLeaveNoKeyHeld() throws {
        let recorder = Recorder()
        let (surface, window) = makeSurface(recorder)
        window.makeFirstResponder(surface)
        for (code, chars) in [(UInt16(123), "\u{F702}"), (124, "\u{F703}"), (51, "\u{7F}"), (117, "\u{F728}")] {
            recorder.sent = []
            surface.keyDown(with: keyEvent(code, chars, flags: .command, in: window))
            let keys = recorder.sent.compactMap { key($0) }
            #expect(keys.map(\.type) == [.down, .up], "key \(code): \(keys.map(\.type))")
            recorder.sent = []
            surface.keyUp(with: NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: .command, timestamp: 0,
                                                 windowNumber: window.windowNumber, context: nil, characters: chars,
                                                 charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!)
            #expect(recorder.sent.isEmpty, "the late real up of \(code) sends nothing")
        }
        surface.dropFocus()
        #expect(recorder.sent.isEmpty, "no key left held")
        // A plain key still waits for its real up.
        surface.keyDown(with: keyEvent(123, "\u{F702}", in: window))
        #expect(recorder.sent.compactMap { key($0) }.map(\.type) == [.down])
    }

    /// A click (and becoming first responder) makes the tab the scene's focused browser.
    @Test func clickingOrFocusingTheSurfaceReportsFocus() {
        let recorder = Recorder()
        let (surface, window) = makeSurface(recorder)
        var focused = 0
        surface.onFocus = { focused += 1 }
        window.makeFirstResponder(surface)
        #expect(focused == 1)
        surface.mouseDown(with: mouse(.leftMouseDown, at: CGPoint(x: 500, y: 500), in: window))
        surface.mouseUp(with: mouse(.leftMouseUp, at: CGPoint(x: 500, y: 500), in: window))
        #expect(focused == 2)
    }

    @Test func copyAndCutFillThisMacsPasteboardAndNeverSendKeys() async {
        let recorder = Recorder()
        let pasteboard = NSPasteboard(name: .init("test-\(UUID())"))
        let (surface, _) = makeSurface(recorder, pasteboard: pasteboard)
        #expect(surface.handleShortcut(keyCode: 8, charactersIgnoringModifiers: "c", flags: .command))
        await surface.clipboardTask?.value
        #expect(pasteboard.string(forType: .string) == "picked")
        recorder.selection = nil  // refused / not streaming: the pasteboard keeps what it had
        surface.cut(nil)
        await surface.clipboardTask?.value
        #expect(recorder.copies == [false, true])
        #expect(pasteboard.string(forType: .string) == "picked")
        recorder.selection = ""
        surface.copy(nil)
        await surface.clipboardTask?.value
        #expect(pasteboard.string(forType: .string) == "picked", "an empty selection leaves the pasteboard")
        #expect(recorder.sent.isEmpty)
        pasteboard.releaseGlobally()
    }

    @Test func commandKeysGoDownAndUpAtOnce() {
        let recorder = Recorder()
        let (surface, _) = makeSurface(recorder)
        #expect(surface.handleShortcut(keyCode: 6, charactersIgnoringModifiers: "z", flags: [.command, .shift]))
        #expect(recorder.sent.count == 2)
        #expect(key(recorder.sent.first)?.commands == ["redo"] && key(recorder.sent.last)?.type == .up)
        recorder.sent = []
        surface.selectAll(nil)
        #expect(key(recorder.sent.first)?.commands == ["selectAll"])
        recorder.sent = []
        #expect(!surface.handleShortcut(keyCode: 13, charactersIgnoringModifiers: "w", flags: .command), "⌘W stays the app's")
        #expect(recorder.sent.isEmpty)
    }

    @Test func imeCallsBecomeComposeAndText() {
        let recorder = Recorder()
        let (surface, _) = makeSurface(recorder)
        surface.setMarkedText(NSAttributedString(string: "に"), selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(surface.hasMarkedText() && surface.markedRange() == NSRange(location: 0, length: 1))
        surface.insertText("日", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(recorder.sent == [.compose(.init(text: "に", start: 1, end: 1)), .text("日")])
        #expect(!surface.hasMarkedText())
    }

    @Test func focusLossReleasesAHeldButtonAndKeys() {
        let recorder = Recorder()
        let (surface, window) = makeSurface(recorder)
        surface.mouseDown(with: mouse(.leftMouseDown, at: CGPoint(x: 500, y: 500), in: window))
        surface.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        recorder.sent = []
        surface.dropFocus()
        #expect(recorder.sent.contains(BrowserRemoteTextState.cancelCompose))
        #expect(recorder.sent.contains { if case .mouse(let m) = $0 { m.type == .up && m.button == .left } else { false } })
        #expect(surface.heldButton == nil && !surface.hasMarkedText())
        recorder.sent = []
        window.contentView = nil  // leaving the window: nothing left to release
        #expect(recorder.sent.isEmpty)
    }

    /// A real trackpad magnify event through `magnify(with:)`: the view zooms, the page gets nothing.
    @Test func aMagnifyEventZoomsTheViewOnly() throws {
        let recorder = Recorder()
        let (surface, _) = makeSurface(recorder)
        let cg = try #require(CGEvent(source: nil))
        cg.type = try #require(CGEventType(rawValue: 29))  // gesture
        cg.setIntegerValueField(try #require(CGEventField(rawValue: 110)), value: 8)  // its HID type: magnify
        cg.setDoubleValueField(try #require(CGEventField(rawValue: 113)), value: 0.5)  // magnification
        let event = try #require(NSEvent(cgEvent: cg))
        try #require(event.type == .magnify && event.magnification == 0.5)
        surface.magnify(with: event)
        #expect(abs(surface.viewport.mapping.zoom - 1.5) < 1e-9)
        #expect(recorder.sent.isEmpty)
    }

    /// A plain key through the window's real input context goes as ONE key down carrying its text; focus loss then
    /// sends its up.
    @Test func aPlainKeyThroughTheInputContextThenFocusLossSendsItsUp() throws {
        let recorder = Recorder()
        let (surface, window) = makeSurface(recorder)
        window.makeFirstResponder(surface)
        surface.keyDown(with: keyEvent(0, "a", in: window))
        let down = try #require(key(recorder.sent.first))
        #expect(recorder.sent.count == 1 && down.type == .down && down.text == "a" && down.code == "KeyA")
        recorder.sent = []
        window.makeFirstResponder(nil)
        #expect(recorder.sent.count == 1 && key(recorder.sent.first)?.type == .up && key(recorder.sent.first)?.code == "KeyA")
    }

    /// #545: a modifier key alone reaches the page (`flagsChanged`); Fn doesn't; focus loss lets go of a held one.
    @Test func modifierKeysAloneGoToThePageAndFocusLossReleasesThem() throws {
        let recorder = Recorder()
        let (surface, window) = makeSurface(recorder)
        window.makeFirstResponder(surface)
        func flags(_ code: UInt16, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: 0,
                                          windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                                          isARepeat: false, keyCode: code))
        }
        surface.flagsChanged(with: try flags(0x38, .shift))
        surface.flagsChanged(with: try flags(0x3D, [.shift, .option]))
        surface.flagsChanged(with: try flags(0x3D, .shift))
        surface.flagsChanged(with: try flags(0x3F, [.shift, .function]))
        #expect(recorder.sent.map { key($0)?.code } == ["ShiftLeft", "AltRight", "AltRight"])
        #expect(recorder.sent.map { key($0)?.type } == [.down, .down, .up])
        recorder.sent = []
        window.makeFirstResponder(nil)
        #expect(recorder.sent == [.key(.init(type: .up, vk: 16, code: "ShiftLeft", key: "Shift", text: "", modifiers: 0, commands: []))])
    }

    /// The window resigning key (or the app deactivating) sends no keyUp/mouseUp to the view: held keys and the held
    /// button go up then.
    @Test func resigningKeyOrDeactivatingReleasesWhatThePageHolds() throws {
        let recorder = Recorder()
        let (surface, window) = makeSurface(recorder)
        window.makeFirstResponder(surface)
        surface.keyDown(with: keyEvent(0, "a", in: window))
        recorder.sent = []
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        #expect(recorder.sent.count == 1 && key(recorder.sent.first)?.type == .up)
        surface.mouseDown(with: mouse(.leftMouseDown, at: CGPoint(x: 500, y: 500), in: window))
        recorder.sent = []
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        #expect(recorder.sent.contains { if case .mouse(let m) = $0 { m.type == .up && m.button == .left } else { false } })
        #expect(surface.heldButton == nil)
        // Another window resigning key is not this one's business.
        recorder.sent = []
        surface.keyDown(with: keyEvent(0, "a", in: window))
        recorder.sent = []
        let other = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
        other.isReleasedWhenClosed = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: other)
        #expect(recorder.sent.isEmpty)
    }

    /// ⌘V over an open composition cancels only the composition (no ups for held keys), then pastes.
    @Test func pasteOverACompositionCancelsOnlyTheComposition() {
        let recorder = Recorder()
        let pasteboard = NSPasteboard(name: .init("test-\(UUID())"))
        let (surface, window) = makeSurface(recorder, pasteboard: pasteboard)
        window.makeFirstResponder(surface)
        surface.keyDown(with: keyEvent(123, "\u{F702}", in: window))  // ← held
        surface.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        pasteboard.clearContents()
        pasteboard.setString("pasted", forType: .string)
        recorder.sent = []
        surface.paste(nil)
        #expect(recorder.sent == [BrowserRemoteTextState.cancelCompose, .text("pasted")])
        #expect(!surface.hasMarkedText() && surface.text.downKeys.keys.sorted() == [123])
        pasteboard.releaseGlobally()
    }

    /// The shortcut is the character: Dvorak's ⌘C (key code 34) copies, the key at QWERTY C's code typing "j" doesn't.
    @Test func shortcutsFollowTheLayoutsCharacter() async {
        let recorder = Recorder()
        let pasteboard = NSPasteboard(name: .init("test-\(UUID())"))
        let (surface, _) = makeSurface(recorder, pasteboard: pasteboard)
        #expect(surface.handleShortcut(keyCode: 34, charactersIgnoringModifiers: "c", flags: .command))
        await surface.clipboardTask?.value
        #expect(pasteboard.string(forType: .string) == "picked")
        #expect(!surface.handleShortcut(keyCode: 8, charactersIgnoringModifiers: "j", flags: .command))
        #expect(recorder.copies == [false] && recorder.sent.isEmpty)
        pasteboard.releaseGlobally()
    }

    @Test func theAccessibilityValueNamesTheVideoSize() {
        let (surface, _) = makeSurface(Recorder())
        #expect(surface.accessibilityValue() as? String == "video 1600x900")
        surface.viewport.mapping.videoSize = .zero
        #expect(surface.accessibilityValue() as? String == "no video")
    }
}

@Suite(.timeLimit(.minutes(1))) struct BrowserRemoteOverlayTests {
    @Test func phases() {
        #expect(BrowserRemoteOverlayContent.of(phase: .idle, hasVideo: false) == .connecting)
        #expect(BrowserRemoteOverlayContent.of(phase: .attaching, hasVideo: false) == .connecting)
        #expect(BrowserRemoteOverlayContent.of(phase: .streaming, hasVideo: false) == .connecting)
        #expect(BrowserRemoteOverlayContent.of(phase: .streaming, hasVideo: true) == .none)
        #expect(BrowserRemoteOverlayContent.of(phase: .reconnecting, hasVideo: true) == .reconnecting)
        #expect(BrowserRemoteOverlayContent.of(phase: .reconnecting, hasVideo: true).title == "Reconnecting…")
        #expect(BrowserRemoteOverlayContent.of(phase: .ended(.tabGone), hasVideo: true).title == "The host closed this page.")
        #expect(BrowserRemoteOverlayContent.of(phase: .failed("Nope"), hasVideo: false) == .failed("Nope"))
        #expect(BrowserRemoteOverlayContent.of(phase: .ended(.stopped), hasVideo: false).offersRetry)
        #expect(BrowserRemoteOverlayContent.of(phase: .ended(.detached), hasVideo: false).offersRetry)
        #expect(BrowserRemoteOverlayContent.of(phase: .startTimedOut, hasVideo: false).offersRetry)
        #expect(!BrowserRemoteOverlayContent.of(phase: .reconnecting, hasVideo: false).offersRetry)
    }

    /// #418: the docked inspector's ends never say the page closed (the page above it may well stream on).
    @Test func theInspectorsEndsNameTheInspector() {
        func title(_ phase: BrowserMediaPhase) -> String? { BrowserRemoteOverlayContent.of(phase: phase, hasVideo: true, surface: .inspector).title }
        #expect(title(.ended(.tabGone)) == "The inspector closed.")
        #expect(title(.ended(.detached)) == "This inspector is shown elsewhere.")
        #expect(title(.startTimedOut) == "The host didn't start sending the inspector.")
        #expect(title(.ended(.stopped)) == "The browser on the host stopped.")
        #expect(title(.failed("Nope")) == "Nope")
        #expect(BrowserRemoteOverlayContent.of(phase: .streaming, hasVideo: true, surface: .inspector) == .none)
        #expect(BrowserRemoteOverlayContent.of(phase: .ended(.tabGone), hasVideo: true, surface: .inspector).isFailure)
    }
}

/// `.ended(.tabGone)` with the tab still in its session restarts the video, bounded; a stream resets the count.
@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserRemoteRestartsTests {
    private final class Sleeps: @unchecked Sendable {
        var delays: [Duration] = []
    }

    @Test func aTabGoneWhileTheTabExistsRestartsTwiceThenStops() async {
        let sleeps = Sleeps()
        let restarts = BrowserRemoteRestarts(sleep: { @MainActor delay in sleeps.delays.append(delay) })
        var started = 0
        for _ in 0..<3 {
            restarts.phaseChanged(.ended(.tabGone), tabExists: true) { started += 1 }
            await restarts.pending?.value
        }
        #expect(started == 2 && sleeps.delays == BrowserRemoteRestarts.delays)
        // A stream that came back resets the count.
        restarts.phaseChanged(.streaming, tabExists: true) {}
        restarts.phaseChanged(.ended(.tabGone), tabExists: true) { started += 1 }
        await restarts.pending?.value
        #expect(started == 3)
    }

    @Test func aClosedTabOrOtherEndsNeverRestart() async {
        let restarts = BrowserRemoteRestarts(sleep: { _ in })
        var started = 0
        restarts.phaseChanged(.ended(.tabGone), tabExists: false) { started += 1 }
        restarts.phaseChanged(.ended(.stopped), tabExists: true) { started += 1 }
        restarts.phaseChanged(.failed("x"), tabExists: true) { started += 1 }
        #expect(restarts.pending == nil && started == 0)
    }

    @Test func cancelDropsThePendingRestart() async {
        let restarts = BrowserRemoteRestarts(sleep: { _ in try await Task.sleep(for: .seconds(30)) })
        var started = 0
        restarts.phaseChanged(.ended(.tabGone), tabExists: true) { started += 1 }
        let pending = restarts.pending
        restarts.cancel()
        await pending?.value
        #expect(started == 0 && restarts.pending == nil)
    }
}
