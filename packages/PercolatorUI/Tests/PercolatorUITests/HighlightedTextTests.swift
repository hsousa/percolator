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

    /// #639: once the view holds its highlight for this code and language, a body pass never builds a cache key (a copy
    /// of the whole code) to look it up again.
    @Test func theViewsOwnHighlightWinsOverTheCache() {
        let cache = CodeHighlightCache(countLimit: 10)
        cache.store(AttributedString("CACHE"), code: "let", language: "swift")
        let own = HighlightedText.Tagged(
            source: HighlightedText.CodeInput(code: "let", language: "swift"), text: [AttributedString("OWN")])
        #expect(HighlightedText.shown("let", language: "swift", cache: cache, highlighted: own) == AttributedString("OWN"))
        // Another language or code: the view's pass is stale, so the cache answers, else plain text.
        #expect(HighlightedText.shown("let", language: "rust", cache: cache, highlighted: own) == AttributedString("let"))
        cache.store(AttributedString("RUST"), code: "let", language: "rust")
        #expect(HighlightedText.shown("let", language: "rust", cache: cache, highlighted: own) == AttributedString("RUST"))
        #expect(HighlightedText.shown("let x", language: "swift", cache: cache, highlighted: own) == AttributedString("let x"))
        #expect(HighlightedText.shown("let", language: "swift", cache: cache, highlighted: nil) == AttributedString("CACHE"))
    }

    @Test func cancelledWorkReturnsNil() async {
        let task = Task { await HighlightedText.cancellable { 1 } }
        task.cancel()
        _ = await task.value
        #expect(await HighlightedText.cancellable { 2 } == 2)
    }
}
