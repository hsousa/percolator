import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// Incremental highlighting (#1170): what an edit restyles, and that it matches a full highlight.
@MainActor @Suite(.timeLimit(.minutes(1))) struct EditorHighlighterTests {
    private func loaded(_ text: String, language: String = "swift") async -> EditorHighlighter {
        let highlighter = EditorHighlighter(language: language)
        var ready = false
        highlighter.load({ text }, ready: { ready = true })
        #expect(await waitUntil { ready })
        return highlighter
    }

    /// Spans the full-file highlighter gives inside `range`, clipped to it.
    private func full(_ text: String, in range: Range<Int>) -> [HighlightSpan] {
        TreeSitterHighlighter().spans(for: text, language: "swift").compactMap { span in
            let lower = max(span.range.lowerBound, range.lowerBound), upper = min(span.range.upperBound, range.upperBound)
            return lower < upper ? HighlightSpan(range: lower ..< upper, kind: span.kind) : nil
        }
    }

    private func colours(_ spans: [HighlightSpan]) -> Set<String> {
        Set(spans.map { "\($0.range):\($0.kind)" })
    }

    @Test func visibleLinesMatchAFullHighlightAndAreStyledOnce() async {
        let text = "let a = 1\n// note\nfunc f() { return \"s\" }\n"
        let highlighter = await loaded(text)
        let lines = EditorLineIndex(text)
        let restyles = highlighter.restyle(visible: 0 ..< 12, lines: lines, text: text as NSString)
        // Whole lines: the first two.
        #expect(restyles.map(\.range) == [0 ..< 18])
        #expect(colours(restyles.flatMap(\.spans)) == colours(full(text, in: 0 ..< 18)))
        #expect(highlighter.restyle(visible: 0 ..< 12, lines: lines, text: text as NSString).isEmpty, "already current")
        let rest = highlighter.restyle(visible: 0 ..< text.utf16.count, lines: lines, text: text as NSString)
        #expect(rest.map(\.range) == [18 ..< text.utf16.count])
    }

    @Test func anEditInALargeFileRestylesOnlyNearbyLines() async throws {
        let line = "let value = compute(\"text\", 42) // trailing\n"
        let original = String(repeating: line, count: 2_000)
        let highlighter = await loaded(original)
        var lines = EditorLineIndex(original)
        let mirror = NSMutableString(string: original)
        _ = highlighter.restyle(visible: 0 ..< mirror.length, lines: lines, text: mirror)
        #expect(highlighter.styled.count == mirror.length)

        // Type a character in the middle of line 1 000.
        let offset = lines.start(ofLine: 1_000) + 4
        let op = TextOp(offset: offset, length: 0, text: "x")
        let before = lines
        mirror.replaceCharacters(in: NSRange(location: offset, length: 0), with: "x")
        lines.apply(op, after: mirror as String)
        highlighter.apply(op, before: before, after: lines, text: mirror)
        let stale = IndexSet(integersIn: 0 ..< mirror.length).subtracting(highlighter.styled)
        #expect(!stale.isEmpty)
        #expect(stale.count < 10 * line.utf16.count, "only lines around the edit lost their colours")
        #expect(stale.contains(offset))

        let restyles = highlighter.restyle(visible: 0 ..< mirror.length, lines: lines, text: mirror)
        let range = try #require(restyles.first?.range)
        #expect(colours(restyles.flatMap(\.spans)) == colours(full(mirror as String, in: range)))
    }

    @Test func aCommentOpenedRestylesWhatItSwallows() async {
        // The closing `*/` is already there: opening the comment turns the lines between into comment.
        let text = "x\nlet b = 2\n*/\nlet c = 3\n"
        let highlighter = await loaded(text)
        var lines = EditorLineIndex(text)
        let mirror = NSMutableString(string: text)
        _ = highlighter.restyle(visible: 0 ..< mirror.length, lines: lines, text: mirror)
        let op = TextOp(offset: 0, length: 0, text: "/*")
        let before = lines
        mirror.replaceCharacters(in: NSRange(location: 0, length: 0), with: "/*")
        lines.apply(op, after: mirror as String)
        highlighter.apply(op, before: before, after: lines, text: mirror)
        let restyles = highlighter.restyle(visible: 0 ..< mirror.length, lines: lines, text: mirror)
        let commented = restyles.flatMap(\.spans).filter { $0.kind == .comment }
        #expect(commented.contains { $0.range.lowerBound == 0 && $0.range.upperBound >= lines.start(ofLine: 2) },
                "the comment now spans the line below the edit")
    }

    @Test func styledRangesMoveWithTheText() {
        var set = IndexSet(integersIn: 0 ..< 10)
        set = EditorHighlighter.shifted(set, by: TextOp(offset: 4, length: 2, text: "abcd"))
        #expect(set == IndexSet(integersIn: 0 ..< 4).union(IndexSet(integersIn: 8 ..< 12)))
        set = EditorHighlighter.shifted(set, by: TextOp(offset: 2, length: 3, text: ""))
        #expect(set == IndexSet(integersIn: 0 ..< 2).union(IndexSet(integersIn: 5 ..< 9)))
    }

    @Test func plainLanguagesNeverColour() {
        let highlighter = EditorHighlighter(language: "txt")
        #expect(!highlighter.highlights)
        #expect(highlighter.restyle(visible: 0 ..< 3, lines: EditorLineIndex("abc"), text: "abc").isEmpty)
    }
}
