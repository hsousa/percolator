import AppKit
import PercolatorUI
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct PaletteKeysTests {
    private func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], _ characters: String? = nil, empty: Bool = false,
                     form: Bool = false) -> PaletteKey? {
        PaletteKeys.key(keyCode: code, modifiers: flags, characters: characters, fieldEmpty: empty, showsForm: form)
    }

    @Test func plainKeysMapToTheirPaletteKeys() {
        #expect(key(126) == .up)
        #expect(key(125) == .down)
        #expect(key(36) == .enter)
        #expect(key(76) == .enter, "the keypad's Enter")
        #expect(key(36, .command) == .commandEnter)
        #expect(key(48) == .tab)
        #expect(key(48, .option) == .optionTab)
        #expect(key(53) == .escape)
        #expect(key(40, .command, "k") == .commandK)
        #expect(key(40, [.command, .capsLock], "K") == .commandK, "caps lock changes nothing")
    }

    @Test func backspaceLeavesOnlyAnEmptyField() {
        #expect(key(51, empty: true) == .backspaceOnEmpty)
        #expect(key(51) == nil, "the field deletes its text")
    }

    @Test func aFormMovesBetweenItsFieldsWithTabAndShiftTab() {
        #expect(key(48, form: true) == .tab, "the model moves the focus: AppKit's loop doesn't reach a panel's fields")
        #expect(key(48, .shift, form: true) == .shiftTab)
        #expect(key(48, .shift) == nil, "no ⇧⇥ outside a form")
    }

    @Test func aFormKeepsBackspaceForItsFields() {
        #expect(key(51, empty: true, form: true) == nil)
        #expect(key(36, form: true) == .enter, "Return still submits")
    }

    /// #866: New Session's composer takes every key but ⌘K (↵ creates, ↑/↓ and ⇥ edit, its popover's Esc first); an Esc
    /// it leaves comes back through `cancelOperation`.
    @Test func newSessionsComposerKeepsEveryKeyButCommandK() {
        for (code, flags) in [(36, NSEvent.ModifierFlags()), (36, .command), (126, []), (125, []), (48, []), (53, []), (51, [])] {
            #expect(PaletteKeys.key(
                keyCode: UInt16(code), modifiers: flags, characters: nil, fieldEmpty: true, showsForm: false, showsComposer: true) == nil)
        }
        #expect(PaletteKeys.key(
            keyCode: 40, modifiers: .command, characters: "k", fieldEmpty: true, showsForm: false, showsComposer: true) == .commandK)
    }

    /// The ⌘Return that closed a palette, held or pressed twice, never allows a request in the window behind.
    @MainActor @Test func aHeldCommandReturnStaysThePalettes() throws {
        func press(_ time: TimeInterval, code: UInt16 = 36, flags: NSEvent.ModifierFlags = .command, held: Bool = false) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: time, windowNumber: 0, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: held, keyCode: code))
        }
        let held = HeldReturnGuard(pressedAt: 100)
        #expect(held.takes(try press(102, held: true)), "a repeat, however slow the first")
        #expect(held.takes(try press(102.05)), "a quick second press")
        #expect(!held.takes(try press(110)), "a press of its own")
        #expect(!held.takes(try press(102.06, flags: [])), "no ⌘")
        #expect(!held.takes(try press(102.06, code: 0)), "another key")
        let panel = PalettePanel()
        _ = panel.performKeyEquivalent(with: try press(7))
        #expect(panel.commandReturnAt == 7)
    }

    @MainActor @Test func anAppShortcutNeverReachesTheMenu() throws {
        let chords: [(UInt16, NSEvent.ModifierFlags, String)] = [
            (17, .command, "t"), (2, .command, "d"), (18, .command, "1"), (45, [.command, .shift], "N"),
            (30, [.command, .shift], "}"), (34, [.command, .option], "i"),
        ]
        for (code, flags, characters) in chords {
            let event = try chord(code, flags, characters)
            #expect(PaletteKeys.isAppShortcut(event), "\(characters)")
            #expect(PalettePanel().performKeyEquivalent(with: event), "\(characters)")
        }
    }

    @MainActor @Test func otherChordsStayTheSystemsAndTheFields() throws {
        let chords: [(UInt16, NSEvent.ModifierFlags, String)] = [
            (12, .command, "q"), (8, .command, "c"), (9, .command, "v"), (0, .command, "a"), (6, .command, "z"),
            (4, .command, "h"), (17, [.command, .control], "t"), (17, [], "t"),
        ]
        for (code, flags, characters) in chords {
            #expect(!PaletteKeys.isAppShortcut(try chord(code, flags, characters)), "\(characters)")
        }
    }

    private func chord(_ code: UInt16, _ flags: NSEvent.ModifierFlags, _ characters: String) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    /// A click on the card that no control took reaches the margin view through the responder chain: only one outside the
    /// card closes the palette.
    @Test func onlyAClickOutsideTheCardCloses() {
        let card = NSRect(x: 54, y: 54, width: 600, height: 420)
        #expect(!PaletteMarginView.closes(at: NSPoint(x: 300, y: 200), card: card))
        #expect(!PaletteMarginView.closes(at: NSPoint(x: 54, y: 54), card: card))
        #expect(PaletteMarginView.closes(at: NSPoint(x: 20, y: 200), card: card))
        #expect(PaletteMarginView.closes(at: NSPoint(x: 300, y: 500), card: card))
    }

    @Test func otherChordsGoToTheField() {
        #expect(key(0, .command, "a") == nil)
        #expect(key(126, .shift) == nil, "⇧↑ extends the field's selection")
        #expect(key(40, [.command, .shift], "k") == nil)
    }
}

@Suite(.timeLimit(.minutes(1))) struct PalettePanelMotionTests {
    @Test func thePanelZoomsWithTheFadeUnlessReduceMotion() {
        #expect(PalettePanelMotion(reduceMotion: false).hiddenScale < 1)
        #expect(PalettePanelMotion(reduceMotion: true).hiddenScale == 1, "Reduce Motion fades only")
        let motion = PalettePanelMotion(reduceMotion: false)
        #expect(motion.disappear < motion.appear, "it leaves quicker than it comes")
    }
}
