import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The UIKit editor's op mapping (#1173): UIKit's asked and unasked changes -> one op per edit, a composition (marked
/// text, dictation) committed once.
@Suite(.timeLimit(.minutes(1))) struct EditorTextInputTests {
    /// A `UITextView` stand-in: its text, the document's mirror and the input, fed the way UIKit reports changes.
    private struct View {
        var text: String
        var mirror: String
        var input = EditorTextInput()
        var ending = EditorLineEnding.lf
        var commits: [EditorTextInput.Commit] = []

        init(_ text: String) {
            self.text = text
            mirror = text
        }

        /// UIKit asks first (typing, paste, autocorrect), then changes and reports. Returns the input's decision.
        @discardableResult
        mutating func asked(_ range: Range<Int>, _ replacement: String, composing: Bool = false) throws -> EditorTextInput.Decision {
            let decision = input.willChange(
                range: NSRange(location: range.lowerBound, length: range.count), text: replacement, length: text.utf16.count,
                composing: composing, ending: ending
            )
            guard decision == .accept else { return decision }
            try unasked(range, replacement, composing: composing)
            return decision
        }

        /// UIKit changes the text without asking (marked text, dictation, the find navigator's Replace), then reports.
        mutating func unasked(_ range: Range<Int>, _ replacement: String, composing: Bool = false) throws {
            text = try TextOT.apply([TextOp(offset: range.lowerBound, length: range.count, text: replacement)], to: text)
            try changed(composing: composing)
        }

        /// `textViewDidChange`: a commit goes to the document (its mirror follows).
        mutating func changed(composing: Bool = false) throws {
            guard let commit = input.didChange(text: text as NSString, mirror: mirror as NSString, composing: composing) else { return }
            mirror = try TextOT.apply([commit.op], to: mirror)
            commits.append(commit)
        }
    }

    @Test func typingACharacterIsOneKeystroke() throws {
        var view = View("let x")
        try view.asked(5 ..< 5, "y")
        #expect(view.commits == [.init(op: TextOp(offset: 5, length: 0, text: "y"), typing: true)])
        #expect(view.mirror == view.text)
        #expect(!view.input.hasPending)
    }

    @Test func backspaceIsAKeystrokeAndPasteIsNot() throws {
        var view = View("abc")
        try view.asked(2 ..< 3, "")
        try view.asked(0 ..< 0, "xyz")
        #expect(view.commits.map(\.typing) == [true, false])
        #expect(view.mirror == "xyzab")
    }

    @Test func pastedBreaksBecomeTheFilesEnding() throws {
        var view = View("a\r\nb")
        view.ending = .crlf
        let decision = try view.asked(1 ..< 1, "x\ny")
        #expect(decision == .insert("x\r\ny"))
        #expect(view.commits.isEmpty)
        // The host inserts the normalized text: asked again, accepted.
        #expect(try view.asked(1 ..< 1, "x\r\ny") == .accept)
        #expect(view.mirror == "ax\r\ny\r\nb")
    }

    /// IME (#1173 test): marked text set step by step without asking, then committed: ONE op, from the text before the
    /// composition to the result, never one per step.
    @Test func markedTextCommitsOnce() throws {
        var view = View("say ")
        try view.unasked(4 ..< 4, "k", composing: true)
        try view.unasked(4 ..< 5, "か", composing: true)
        try view.unasked(4 ..< 5, "かん", composing: true)
        try view.unasked(4 ..< 6, "漢", composing: true)
        #expect(view.commits.isEmpty)
        #expect(view.input.hasPending && view.input.hasComposition)
        try view.changed()  // unmarked: committed
        #expect(view.commits == [.init(op: TextOp(offset: 4, length: 0, text: "漢"), typing: false)])
        #expect(view.mirror == "say 漢")
        #expect(!view.input.hasPending)
    }

    /// A composition's steps UIKit does ask about are never normalized (the composition is the person's) and still
    /// commit once.
    @Test func askedCompositionStepsCommitOnce() throws {
        var view = View("")
        view.ending = .crlf
        #expect(try view.asked(0 ..< 0, "\n", composing: true) == .accept)
        try view.asked(0 ..< 1, "に", composing: true)
        try view.changed()
        #expect(view.commits.map(\.op) == [TextOp(offset: 0, length: 0, text: "に")])
    }

    /// Dictation (#1173 test): results land and are revised while it runs, unasked; nothing goes to the document until it
    /// ends, then one op.
    @Test func dictationCommitsOnceItEnds() throws {
        var view = View("note: ")
        view.input.dictationStarted()
        try view.unasked(6 ..< 6, "hello")
        try view.unasked(6 ..< 11, "hello world")
        try view.asked(17 ..< 17, ".")
        #expect(view.commits.isEmpty)
        view.input.dictationEnded()
        try view.changed()
        #expect(view.commits == [.init(op: TextOp(offset: 6, length: 0, text: "hello world."), typing: false)])
        #expect(view.mirror == "note: hello world.")
    }

    /// The find navigator's Replace All (or any change UIKit makes unasked): the difference with the document is one op.
    @Test func unaskedChangeIsDiffed() throws {
        var view = View("a1 b1 c1")
        view.text = "a2 b2 c2"
        try view.changed()
        #expect(view.commits.map(\.op) == [TextOp(offset: 1, length: 7, text: "2 b2 c2")])
        #expect(view.mirror == "a2 b2 c2")
    }

    /// A pile that started from another text than the document's (UIKit changed it unasked first, in the same turn):
    /// diffed instead of trusted.
    @Test func pileFromAnotherTextIsDiffed() throws {
        var view = View("abc")
        view.text = "Xabc"
        _ = view.input.willChange(range: NSRange(location: 4, length: 0), text: "d", length: 4, composing: false, ending: .lf)
        view.text = "Xabcd"
        try view.changed()
        #expect(view.commits == [.init(op: TextOp(offset: 0, length: 3, text: "Xabcd"), typing: false)])
        #expect(view.mirror == "Xabcd")
    }

    /// An asked change not yet made is pending but no composition: a selection report must not commit it early.
    @Test func anAskedChangeIsPendingButNoComposition() {
        var input = EditorTextInput()
        _ = input.willChange(range: NSRange(location: 0, length: 0), text: "a", length: 0, composing: false, ending: .lf)
        #expect(input.hasPending)
        #expect(!input.hasComposition)
    }

    @Test func resetDropsThePileButKeepsDictation() throws {
        var view = View("x")
        view.input.dictationStarted()
        _ = view.input.willChange(range: NSRange(location: 1, length: 0), text: "y", length: 1, composing: false, ending: .lf)
        view.input.reset()
        #expect(!view.input.hasPending)
        #expect(view.input.dictating)
    }

    @Test func noChangeCommitsNothing() throws {
        var view = View("same")
        try view.changed()
        #expect(view.commits.isEmpty)
    }

    // MARK: Diff

    @Test(arguments: [
        ("abc", "abc", nil),
        ("abc", "abcd", TextOp(offset: 3, length: 0, text: "d")),
        ("abc", "bc", TextOp(offset: 0, length: 1, text: "")),
        ("aaa", "aa", TextOp(offset: 2, length: 1, text: "")),
        ("", "new", TextOp(offset: 0, length: 0, text: "new")),
        ("gone", "", TextOp(offset: 0, length: 4, text: "")),
        ("one two", "one 2", TextOp(offset: 4, length: 3, text: "2")),
    ] as [(String, String, TextOp?)])
    func diff(old: String, new: String, op: TextOp?) {
        #expect(EditorTextDiff.op(from: old as NSString, to: new as NSString) == op)
    }

    /// 😀 and 😃 share their high surrogate: the op replaces the whole pair, never half of it.
    @Test func diffKeepsSurrogatePairsWhole() throws {
        let op = try #require(EditorTextDiff.op(from: "a😀b" as NSString, to: "a😃b" as NSString))
        #expect(op == TextOp(offset: 1, length: 2, text: "😃"))
        // Same low surrogate, different high one (U+1F600 vs U+2F600 are D83D DE00 / D87D DE00).
        let low = try #require(EditorTextDiff.op(from: "x\u{1F600}" as NSString, to: "x\u{2F600}" as NSString))
        #expect(low == TextOp(offset: 1, length: 2, text: "\u{2F600}"))
    }

    /// Longer than one compare chunk on both ends.
    @Test func diffAcrossChunks() {
        let head = String(repeating: "h", count: 9000), tail = String(repeating: "t", count: 9000)
        let op = EditorTextDiff.op(from: (head + "old" + tail) as NSString, to: (head + "new!" + tail) as NSString)
        #expect(op == TextOp(offset: 9000, length: 3, text: "new!"))
    }

    /// Ops land in order, each on the text the one before left: an op past that end means the view is out of step.
    @Test func opsFitOnlyWithinTheTextEachLeaves() {
        #expect(EditorTextDiff.fits([TextOp(offset: 0, length: 3, text: "abcdef"), TextOp(offset: 5, length: 1, text: "")], length: 3))
        #expect(!EditorTextDiff.fits([TextOp(offset: 2, length: 2, text: "x")], length: 3))
        #expect(!EditorTextDiff.fits([TextOp(offset: 0, length: 3, text: ""), TextOp(offset: 1, length: 0, text: "x")], length: 3))
        #expect(!EditorTextDiff.fits([TextOp(offset: -1, length: 0, text: "x")], length: 3))
        #expect(EditorTextDiff.fits([TextOp(offset: 1, length: 0, text: "😀")], length: 1))
        #expect(EditorTextDiff.fits([], length: 0))
    }

    @Test func aSelectionIsClampedToTheText() {
        #expect(EditorTextDiff.clamped(EditorSelection(location: 2, length: 3), length: 10) == NSRange(location: 2, length: 3))
        #expect(EditorTextDiff.clamped(EditorSelection(location: 8, length: 5), length: 10) == NSRange(location: 8, length: 2))
        #expect(EditorTextDiff.clamped(EditorSelection(location: 12, length: 1), length: 10) == NSRange(location: 10, length: 0))
        #expect(EditorTextDiff.clamped(EditorSelection(location: -1, length: 1), length: 10) == NSRange(location: 0, length: 1))
    }
}
