import AppKit
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

/// #323: the surface's text input client records, never performs; the host's caret answers the IME's queries.
@Suite(.timeLimit(.minutes(1))) struct BrowserTextInputTests {
    static let none = NSRange(location: NSNotFound, length: 0)

    @Test func callsEncodeAsTheHostReadsThem() {
        let calls: [BrowserTextCall] = [
            .insert("a", replacement: Self.none),
            .mark("か", selected: NSRange(location: 1, length: 0), replacement: Self.none),
            .unmark,
            .command("insertNewline:"),
        ]
        #expect(BrowserTextCall.json(calls)
            == #"[{"op":"insert","r":[-1,0],"s":"a"},{"op":"mark","r":[-1,0],"s":"か","sel":[1,0]},{"op":"unmark"},{"op":"cmd","sel":"insertNewline:"}]"#)
        #expect(BrowserTextCall.json([]) == "[]")
    }

    @Test func aKeyPressRecordsItsCallsForTheKey() {
        var state = BrowserTextInputState()
        state.beginKey()
        #expect(state.insert("a", replacement: Self.none) == nil)
        #expect(state.command("moveLeft:") == nil)
        #expect(state.endKey() == [.insert("a", replacement: Self.none), .command("moveLeft:")])
        // Outside a key press (IME candidate clicked, dictation): sent at once.
        #expect(state.insert("b", replacement: Self.none) == [.insert("b", replacement: Self.none)])
        #expect(state.endKey() == [], "no key press open")
    }

    @Test func markedTextIsTrackedLocallyUntilTheHostAnswers() {
        var state = BrowserTextInputState()
        state.apply(BrowserCaret(x: 0, y: 0, w: 1, h: 18, sel: BrowserTextRange(location: 4, length: 0)))
        _ = state.setMarked("かな", selected: NSRange(location: 2, length: 0), replacement: Self.none)
        #expect(state.hasMarkedText && state.markedRange == NSRange(location: 4, length: 2))
        _ = state.setMarked("かなに", selected: NSRange(location: 3, length: 0), replacement: Self.none)
        #expect(state.markedRange == NSRange(location: 4, length: 3), "keeps the composition's start")
        _ = state.unmark()
        #expect(!state.hasMarkedText && state.markedRange.location == NSNotFound)
        _ = state.setMarked("x", selected: NSRange(location: 1, length: 0), replacement: Self.none)
        _ = state.insert("x", replacement: Self.none)
        #expect(!state.hasMarkedText, "an insert ends the composition")
        _ = state.setMarked("", selected: NSRange(location: 0, length: 0), replacement: Self.none)
        #expect(!state.hasMarkedText, "an empty mark is none")
    }

    @Test func composingWithNoKnownCaretIsStillMarked() {
        var state = BrowserTextInputState()
        state.apply(BrowserCaret(x: 0, y: 0, w: 0, h: 0))
        #expect(state.selectedRange.location == NSNotFound)
        _ = state.setMarked("か", selected: NSRange(location: 1, length: 0), replacement: Self.none)
        #expect(state.hasMarkedText && state.markedRange == NSRange(location: 0, length: 1))
    }

    @Test func theHostsCaretAnswersQueries() {
        var state = BrowserTextInputState()
        let fallback = NSRect(x: 5, y: 6, width: 1, height: 20)
        #expect(state.firstRect(fallback: fallback) == fallback, "before the first report")
        state.apply(BrowserCaret(x: 100, y: 200, w: 0, h: 18, sel: BrowserTextRange(location: 2, length: 1),
                                 marked: BrowserTextRange(location: 1, length: 2)))
        #expect(state.firstRect(fallback: fallback) == NSRect(x: 100, y: 200, width: 0, height: 18))
        #expect(state.selectedRange == NSRange(location: 2, length: 1) && state.markedRange == NSRange(location: 1, length: 2))
        state.apply(BrowserCaret(x: 0, y: 0, w: 0, h: 0))
        #expect(state.selectedRange.location == NSNotFound && !state.hasMarkedText)
        #expect(state.firstRect(fallback: fallback) == fallback, "a zero-height caret isn't one")
        state.reset()
        #expect(state.selectedRange == NSRange(location: 0, length: 0))
    }
}
