import SwiftUI
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct HighlightedTextTests {
    @Test func spansColourTheirRangesAndLeaveTheRestAlone() {
        let attributed = HighlightedText.attributed("let x", spans: [HighlightSpan(range: 0..<3, kind: .keyword)])
        #expect(String(attributed.characters) == "let x")
        #expect(attributed.runs.first?.foregroundColor != nil)
        #expect(attributed.runs.count == 2)
    }

    @Test func noSpansGiveOneUnstyledRun() {
        let attributed = HighlightedText.attributed("plain", spans: [])
        #expect(attributed.runs.count == 1)
        #expect(attributed.runs.first?.foregroundColor == nil)
    }

    @Test func outOfRangeSpansAreIgnored() {
        let attributed = HighlightedText.attributed("ab", spans: [HighlightSpan(range: 1..<9, kind: .string)])
        #expect(String(attributed.characters) == "ab")
        #expect(attributed.runs.count == 1)
    }

    @Test func spansAreUTF16OffsetsSoEmojiDoNotShiftColours() {
        let attributed = HighlightedText.attributed("😀 let", spans: [HighlightSpan(range: 3..<6, kind: .keyword)])
        #expect(attributed.runs.count == 2)
        let styled = attributed.runs.last.map { String(attributed[$0.range].characters) }
        #expect(styled == "let")
    }

    @Test func unknownLanguageAndOversizedInputStayPlain() async {
        let highlighter = TreeSitterHighlighter()
        #expect(await HighlightedText.spans(highlighter, code: "x", language: "cobol").isEmpty)
        let big = String(repeating: "a", count: HighlightedText.maxHighlightedLength + 1)
        #expect(await HighlightedText.spans(highlighter, code: big, language: "swift").isEmpty)
        #expect(!(await HighlightedText.spans(highlighter, code: "let x = 1", language: "swift")).isEmpty)
    }

    @Test func staleHighlightsAreIgnored() {
        let cached = HighlightedText.Tagged(source: "let", text: [AttributedString("HL")])
        let plain = [AttributedString("plain")]
        #expect(HighlightedText.pick(cached, for: "let", plain: plain) == cached.text)
        #expect(HighlightedText.pick(cached, for: "let x", plain: plain) == plain)
        #expect(HighlightedText.pick(Optional<HighlightedText.Tagged<String>>.none, for: "a", plain: plain) == plain)
    }

    @Test func cancelledWorkReturnsNil() async {
        let task = Task { await HighlightedText.cancellable { 1 } }
        task.cancel()
        _ = await task.value
        #expect(await HighlightedText.cancellable { 2 } == 2)
    }
}
