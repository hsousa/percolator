import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// Text view edits -> ops (#1170): what `NSTextStorage` reports per edit, piled up and taken as one op.
@Suite(.timeLimit(.minutes(1))) struct EditorEditTrackerTests {
    /// A text and a tracker fed the way a text view's storage reports edits.
    private struct Storage {
        var text: String
        var tracker = EditorEditTracker()

        init(_ text: String) { self.text = text }

        mutating func replace(_ range: Range<Int>, with replacement: String) throws {
            text = try TextOT.apply([TextOp(offset: range.lowerBound, length: range.count, text: replacement)], to: text)
            let written = range.lowerBound ..< (range.lowerBound + replacement.utf16.count)
            tracker.record(range: written, delta: replacement.utf16.count - range.count, length: text.utf16.count)
        }

        mutating func take() -> TextOp? {
            let units = Array(text.utf16)
            return tracker.take(length: units.count) { String(decoding: units[$0], as: UTF16.self) }
        }
    }

    @Test func typingACharacterIsOneInsertion() throws {
        var storage = Storage("let x")
        try storage.replace(5 ..< 5, with: "y")
        #expect(storage.take() == TextOp(offset: 5, length: 0, text: "y"))
        #expect(storage.tracker.isEmpty)
    }

    @Test func pasteOverASelectionIsOneReplacement() throws {
        var storage = Storage("one two three")
        try storage.replace(4 ..< 7, with: "2\n2")
        #expect(storage.take() == TextOp(offset: 4, length: 3, text: "2\n2"))
    }

    @Test func deletingAcrossLinesIsOneRemoval() throws {
        var storage = Storage("ab\ncd\r\nef")
        try storage.replace(1 ..< 8, with: "")
        #expect(storage.take() == TextOp(offset: 1, length: 7, text: ""))
        #expect(storage.text == "af")
    }

    /// IME: marked text replaced step by step, committed once: one op from the text before composing to the result.
    @Test func markedTextCommitsAsOneOp() throws {
        var storage = Storage("say ")
        try storage.replace(4 ..< 4, with: "n")  // marked "n"
        try storage.replace(4 ..< 5, with: "に")  // marked "に"
        try storage.replace(4 ..< 5, with: "にほ")
        try storage.replace(4 ..< 6, with: "日本")  // committed
        #expect(storage.take() == TextOp(offset: 4, length: 0, text: "日本"))
    }

    @Test func editsAtBothEndsCoverTheSpanBetween() throws {
        var storage = Storage("0123456789")
        try storage.replace(8 ..< 9, with: "X")
        try storage.replace(1 ..< 2, with: "")
        #expect(storage.take() == TextOp(offset: 1, length: 8, text: "234567X"))
    }

    @Test func anEditUndoneBeforeTakingIsNoOp() throws {
        var storage = Storage("abc")
        try storage.replace(1 ..< 1, with: "x")
        try storage.replace(1 ..< 2, with: "")
        #expect(storage.take() == nil)
    }

    @Test func typingCoalescesOnlyContiguousPlainKeystrokes() {
        let typed = TextOp(offset: 4, length: 0, text: "a")
        #expect(EditorTyping.coalesces(TextOp(offset: 5, length: 0, text: "b"), after: typed))
        #expect(!EditorTyping.coalesces(TextOp(offset: 7, length: 0, text: "b"), after: typed), "the caret jumped")
        #expect(!EditorTyping.coalesces(TextOp(offset: 5, length: 0, text: "\n"), after: typed), "Return starts a step")
        #expect(!EditorTyping.coalesces(TextOp(offset: 5, length: 0, text: "bc"), after: typed), "a paste starts a step")
        #expect(!EditorTyping.coalesces(TextOp(offset: 5, length: 0, text: "b"), after: nil))
        let deleted = TextOp(offset: 9, length: 1, text: "")
        #expect(EditorTyping.coalesces(TextOp(offset: 8, length: 1, text: ""), after: deleted), "backspace run")
        #expect(EditorTyping.coalesces(TextOp(offset: 9, length: 1, text: ""), after: deleted), "forward delete run")
        #expect(!EditorTyping.coalesces(TextOp(offset: 9, length: 0, text: "x"), after: deleted))
    }

    @Test func pastedAndTypedBreaksTakeTheFilesLineEnding() {
        #expect(EditorTyping.normalized("a\nb\r\nc\rd", to: .crlf) == "a\r\nb\r\nc\r\nd")
        #expect(EditorTyping.normalized("a\r\nb", to: .lf) == "a\nb")
        #expect(EditorTyping.normalized("a\nb", to: .lf) == nil, "already the file's")
        #expect(EditorTyping.normalized("plain", to: .crlf) == nil)
        #expect(EditorTyping.normalized("\n", to: .cr) == "\r")
    }
}
