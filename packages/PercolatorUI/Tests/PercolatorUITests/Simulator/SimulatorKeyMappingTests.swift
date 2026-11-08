#if os(macOS)
import AppKit
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct SimulatorKeyMappingTests {
    private func map(_ characters: String?, _ keyCode: UInt16 = 0, _ modifiers: NSEvent.ModifierFlags = []) -> [SimulatorKeyAction] {
        SimulatorKeyMapping.actions(characters: characters, keyCode: keyCode, modifiers: modifiers)
    }

    @Test func asciiLettersAndDigitsAreText() {
        #expect(map("a", 0) == [.text("a")])
        #expect(map("7", 26) == [.text("7")])
    }

    @Test func shiftedSymbolsSendTheCharacterTheLayoutProduced() {
        #expect(map("A", 0, .shift) == [.text("A")])
        #expect(map("@", 19, .shift) == [.text("@")])
        #expect(map("~", 50, .shift) == [.text("~")])
    }

    @Test func spaceIsText() {
        #expect(map(" ", 49) == [.text(" ")])
    }

    @Test(arguments: [(UInt16(36), "return"), (76, "return"), (51, "delete"), (48, "tab"), (53, "escape"),
                      (123, "left"), (124, "right"), (125, "down"), (126, "up")])
    func namedKeysGoByKeyCode(_ code: UInt16, _ name: String) {
        // Whatever characters AppKit attached (CR, DEL, private-use arrows) is ignored for these.
        #expect(map("\r", code) == [.key(name)])
        #expect(map("\u{F700}", code) == [.key(name)])
    }

    @Test func shiftTabStaysATab() {
        #expect(map("\u{19}", 48, .shift) == [.key("tab")])
    }

    @Test func multiCharacterEventsCoalesceIntoOneText() {
        #expect(map("ab") == [.text("ab")])
    }

    @Test func nonASCIIAndEmojiAreDroppedSilently() {
        #expect(map("é") == [])
        #expect(map("😀") == [])
        #expect(map("aéb😀c") == [.text("abc")])
    }

    @Test func otherControlCharactersAreDropped() {
        #expect(map("\u{01}", 0) == [])
        #expect(map("\u{7F}", 0) == [])
        #expect(map("a\u{03}b") == [.text("ab")])
    }

    @Test func forwardDeleteAndFunctionKeysAreIgnored() {
        #expect(map("\u{F728}", 117) == [])      // forward delete
        #expect(map("\u{F704}", 122) == [])      // F1
        #expect(map("\u{F729}", 115) == [])      // home
        #expect(map("\u{F72C}", 116) == [])      // page up
    }

    @Test(arguments: [NSEvent.ModifierFlags.command, .control, [.command, .shift], [.control, .option]])
    func commandAndControlEventsAreNotHandled(_ flags: NSEvent.ModifierFlags) {
        #expect(map("c", 8, flags) == [])
        #expect(map(" ", 49, flags) == [])
        #expect(map("\r", 36, flags) == [])
        #expect(map("\u{F702}", 123, flags) == [])
        #expect(SimulatorKeyMapping.disposition(characters: "c", keyCode: 8, modifiers: flags) == .passThrough)
    }

    @Test func optionSendsTheCharacterTheLayoutProduced() {
        // Portuguese / German layouts: Option+2 is "@", Option+7 is "|", Option+8 is "[".
        #expect(map("@", 19, .option) == [.text("@")])
        #expect(map("|", 26, [.option, .shift]) == [.text("|")])
        #expect(map("[", 28, .option) == [.text("[")])
        #expect(map("\\", 42, .option) == [.text("\\")])
    }

    @Test func optionResultsOutsideASCIIAreDroppedAndConsumed() {
        #expect(map("ß", 1, .option) == [])               // Option+S on US
        #expect(map("å", 0, .option) == [])
        #expect(SimulatorKeyMapping.disposition(characters: "ß", keyCode: 1, modifiers: .option) == .dropped)
    }

    @Test func droppedKeysAreConsumedNotPassedOn() {
        let flags = NSEvent.ModifierFlags()
        #expect(SimulatorKeyMapping.disposition(characters: "é", keyCode: 14, modifiers: flags) == .dropped)
        #expect(SimulatorKeyMapping.disposition(characters: "😀", keyCode: 0, modifiers: flags) == .dropped)
        #expect(SimulatorKeyMapping.disposition(characters: "\u{F728}", keyCode: 117, modifiers: flags) == .dropped)
        #expect(SimulatorKeyMapping.disposition(characters: "\u{F704}", keyCode: 122, modifiers: flags) == .dropped)
        #expect(SimulatorKeyMapping.disposition(characters: "", keyCode: 14, modifiers: flags) == .dropped)
        #expect(SimulatorKeyMapping.disposition(characters: nil, keyCode: 14, modifiers: flags) == .dropped)
        #expect(SimulatorKeyMapping.disposition(characters: "a", keyCode: 0, modifiers: flags) == .send([.text("a")]))
    }

    @Test func deadKeyOrIMEMarkedTextHasNoCharacters() {
        #expect(map("", 14) == [])
        #expect(map(nil, 14) == [])
    }

    @Test func requestsKeepOrderTextBeforeKeysPerCall() {
        let actions: [SimulatorKeyAction] = [.text("ab"), .text("c"), .key("return"), .key("tab"), .text("d"), .key("delete")]
        let calls = SimulatorKeyMapping.requests(actions)
        #expect(calls.map(\.text) == ["abc", "d"])
        #expect(calls.map(\.keys) == [["return", "tab"], ["delete"]])
    }

    @Test func requestsStartingWithAKeyHaveEmptyText() {
        let calls = SimulatorKeyMapping.requests([.key("left"), .text("x")])
        #expect(calls.map(\.text) == ["", "x"])
        #expect(calls.map(\.keys) == [["left"], []])
        #expect(SimulatorKeyMapping.requests([]).isEmpty)
    }

    @Test func pasteKeepsASCIIAndNormalisesNewlines() {
        #expect(SimulatorKeyMapping.pasteActions("hi\tthere\r\nx\ry\nz") == [.text("hi\tthere\nx\ny\nz")])
        #expect(SimulatorKeyMapping.pasteActions("aé😀b\u{1B}c") == [.text("abc")])
        #expect(SimulatorKeyMapping.pasteActions("é😀") == [])
        #expect(SimulatorKeyMapping.pasteActions("") == [])
        #expect(SimulatorKeyMapping.pasteActions(nil) == [])
    }
}
#endif
