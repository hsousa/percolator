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

    @Test func aFormKeepsTabAndBackspaceForItsFields() {
        #expect(key(48, form: true) == nil)
        #expect(key(51, empty: true, form: true) == nil)
        #expect(key(36, form: true) == .enter, "Return still submits")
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
