import SwiftUI
import Synchronization
import Testing
@testable import PercolatorUI

/// Finished agent text parsed and highlighted ahead of display, off the main thread (#556).
@Suite(.timeLimit(.minutes(1))) struct MarkdownPrewarmTests {
    private typealias FakeHighlighter = FilePreviewLinesTests.FakeHighlighter

    private static let reply = "Intro with `code`.\n\n```swift\nlet x = 1\n```\n\nThen:\n\n```\nplain\n```"
    private let keyword = [HighlightSpan(range: 0..<3, kind: .keyword)]

    // MARK: Prepared text renders from cache

    @Test(arguments: [false, true]) func aPreparedMessageRendersWithoutParsing(linkingFiles: Bool) {
        let blocks = MarkdownBlockCache(countLimit: 10)
        let highlights = CodeHighlightCache(countLimit: 10)
        MarkdownPrewarm.prepare(Self.reply, linkingFiles: linkingFiles, blocks: blocks, highlights: highlights,
                                highlighter: FakeHighlighter(spans: keyword))
        #expect(blocks.parses == 1)
        // What `AgentMarkdownView` asks on first display.
        let shown = blocks.cached(Self.reply, linkingFiles: linkingFiles)
        #expect(blocks.parses == 1)
        #expect(shown == AgentMarkdown.parse(
            linkingFiles ? TranscriptFileLinks.rewrite(Self.reply) : Self.reply,
            imageScheme: linkingFiles ? TranscriptFileLinks.scheme : nil))
    }

    @Test func preparingHighlightsEveryCodeBlockOnce() throws {
        let highlights = CodeHighlightCache(countLimit: 10)
        let highlighter = FakeHighlighter(spans: keyword)
        MarkdownPrewarm.prepare(Self.reply, linkingFiles: false, blocks: MarkdownBlockCache(countLimit: 10),
                                highlights: highlights, highlighter: highlighter)
        #expect(highlighter.calls == ["swift", nil])
        let swift = try #require(highlights.text("let x = 1", language: "swift"))
        #expect(swift == HighlightedText.attributed("let x = 1", spans: keyword))
        #expect(highlights.text("plain", language: nil) != nil)
        // Preparing again finds both blocks cached.
        MarkdownPrewarm.prepare(Self.reply, linkingFiles: false, blocks: MarkdownBlockCache(countLimit: 10),
                                highlights: highlights, highlighter: highlighter)
        #expect(highlighter.calls.count == 2)
    }

    @Test func linkedAndUnlinkedTextAreCachedApart() {
        let blocks = MarkdownBlockCache(countLimit: 10)
        let text = "See `docs/spec.md`."
        let plain = blocks.parse(text, linkingFiles: false)
        let linked = blocks.parse(text, linkingFiles: true)
        #expect(blocks.parses == 2)
        #expect(plain != linked)
        #expect(linked == AgentMarkdown.parse(TranscriptFileLinks.rewrite(text), imageScheme: TranscriptFileLinks.scheme))
    }

    // MARK: Block cache (#629)

    @Test func aLookupNeverParses() {
        let blocks = MarkdownBlockCache(countLimit: 10)
        #expect(blocks.cached(Self.reply, linkingFiles: false) == nil)
        #expect(blocks.parses == 0)
        let parsed = blocks.parse(Self.reply, linkingFiles: false)
        #expect(blocks.cached(Self.reply, linkingFiles: false) == parsed)
        #expect(blocks.cached(Self.reply, linkingFiles: true) == nil)
        #expect(blocks.parses == 1)
    }

    @Test func anEqualTextBuiltElsewhereHitsTheSameEntry() {
        let blocks = MarkdownBlockCache(countLimit: 10)
        let parsed = blocks.parse("Hello **there**", linkingFiles: false)
        // Another string with the same bytes (no shared storage) finds it: the key is the content, not the storage.
        let rebuilt = ["Hello", "**there**"].joined(separator: " ")
        #expect(blocks.cached(rebuilt, linkingFiles: false) == parsed)
        #expect(MarkdownBlockCache.Key("Hello **there**", linkingFiles: false) == MarkdownBlockCache.Key(rebuilt, linkingFiles: false))
        #expect(MarkdownBlockCache.Key("Hello **there**", linkingFiles: false) != MarkdownBlockCache.Key("Hello **there**", linkingFiles: true))
    }

    @Test func aHashCollisionIsAMissNeverAnotherTextsBlocks() {
        let blocks = MarkdownBlockCache(countLimit: 10)
        let forged = MarkdownBlockCache.Key(digest: 42, length: 5, linkingFiles: false)
        blocks.store(AgentMarkdown.parse("first", imageScheme: nil), text: "first", key: forged)
        #expect(blocks.cached("first", key: forged) != nil)
        #expect(blocks.cached("other", key: forged) == nil)
    }

    @Test func parsesOffTheMainThreadAreNotCountedAsMainThreadParses() async {
        let blocks = MarkdownBlockCache(countLimit: 10)
        // A nonisolated async test runs on the global executor, off the main thread.
        _ = blocks.parse("off main", linkingFiles: false)
        #expect(blocks.parses == 1)
        #expect(blocks.mainThreadParses == 0)
        await MainActor.run { _ = blocks.parse("on main", linkingFiles: false) }
        #expect(blocks.mainThreadParses == 1)
    }

    // MARK: Highlight cache

    @Test func aCodeBlockShowsItsCachedHighlightAtOnce() {
        let highlights = CodeHighlightCache(countLimit: 10)
        let code = "let y = 2"
        #expect(HighlightedText.shown(code, language: "swift", cache: highlights, highlighted: nil) == AttributedString(code))
        let colored = HighlightedText.attributed(code, spans: keyword)
        highlights.store(colored, code: code, language: "swift")
        #expect(HighlightedText.shown(code, language: "swift", cache: highlights, highlighted: nil) == colored)
        // Another language is another entry.
        #expect(HighlightedText.shown(code, language: "python", cache: highlights, highlighted: nil) == AttributedString(code))
    }

    @Test func highlightingFillsTheCacheAndAHitSkipsTheHighlighter() {
        let highlights = CodeHighlightCache(countLimit: 10)
        let highlighter = FakeHighlighter(spans: keyword)
        let first = highlights.highlighted("let z = 3", language: "swift", highlighter: highlighter)
        let second = highlights.highlighted("let z = 3", language: "swift", highlighter: highlighter)
        #expect(first == second)
        #expect(first == HighlightedText.attributed("let z = 3", spans: keyword))
        #expect(highlighter.calls.count == 1)
    }

    @Test func aCodeBlocksOwnPassHighlightsAMissIntoTheCacheAndKeepsAHit() async {
        let highlights = CodeHighlightCache(countLimit: 10)
        let highlighter = FakeHighlighter(spans: keyword)
        let colored = HighlightedText.attributed("let w = 4", spans: keyword)
        let text = await HighlightedText.highlight("let w = 4", language: "swift", cache: highlights, highlighter: highlighter)
        #expect(text == colored)
        #expect(highlights.text("let w = 4", language: "swift") == colored)
        // A hit comes back too (the view keeps it, so an eviction while shown never reverts to plain).
        #expect(await HighlightedText.highlight("let w = 4", language: "swift", cache: highlights, highlighter: highlighter) == colored)
        #expect(highlighter.calls.count == 1)
        let evicted = CodeHighlightCache(countLimit: 10)
        #expect(HighlightedText.shown("let w = 4", language: "swift", cache: evicted,
                                      highlighted: .init(source: .init(code: "let w = 4", language: "swift"), text: [colored])) == colored)
    }

    @Test func anOversizedBlockIsCachedPlainWithoutHighlighting() {
        let highlights = CodeHighlightCache(countLimit: 10)
        let highlighter = FakeHighlighter(spans: keyword)
        let code = String(repeating: "x", count: HighlightedText.maxHighlightedLength + 1)
        #expect(highlights.highlighted(code, language: "swift", highlighter: highlighter) == AttributedString(code))
        #expect(highlighter.calls.isEmpty)
        #expect(highlights.text(code, language: "swift") == AttributedString(code))
    }

    // MARK: Which rows

    @Test func onlyFinishedRepliesArePreparedNewestFirst() {
        let rows: [TranscriptRow] = [
            .text(id: "a", text: "first", isStreaming: false),
            .thinking(id: "t", text: "hmm", isStreaming: false),
            .text(id: "b", text: "second", isStreaming: false),
            .text(id: "c", text: "streaming", isStreaming: true),
        ]
        #expect(MarkdownPrewarm.texts(rows) == ["second", "first"])
        #expect(MarkdownPrewarm.texts([]) == [])
        #expect(MarkdownPrewarm.finishedCount(rows) == 2)
        #expect(MarkdownPrewarm.texts(rows, limit: 1) == ["second"])
    }

    @Test func aSubagentsFinishedRepliesArePreparedToo() {
        let children: [TranscriptRow] = [
            .text(id: "c1", text: "child one", isStreaming: false),
            .text(id: "c2", text: "child streaming", isStreaming: true),
            .text(id: "c3", text: "child two", isStreaming: false),
        ]
        let rows: [TranscriptRow] = [
            .text(id: "a", text: "first", isStreaming: false),
            .tool(ToolRow(id: "t", name: "Task", input: .object([:]), result: nil, children: children)),
        ]
        #expect(MarkdownPrewarm.texts(rows) == ["child one", "child two", "first"])
    }

    @Test func aBigBatchIsCappedBelowTheCacheLimitsKeepingTheNewest() {
        #expect(MarkdownPrewarm.batchLimit * 2 <= 2000)
        let rows = (0..<(MarkdownPrewarm.batchLimit + 10)).map { TranscriptRow.text(id: "\($0)", text: "t\($0)", isStreaming: false) }
        let texts = MarkdownPrewarm.texts(rows)
        #expect(texts.count == MarkdownPrewarm.batchLimit)
        #expect(texts.first == "t\(MarkdownPrewarm.batchLimit + 9)")
    }

    @Test func theTablePreparesTheFinishedRepliesItInsertedOrChanged() {
        let old: [TranscriptItem] = [
            .row(.text(id: "a", text: "kept", isStreaming: false)),
            .row(.text(id: "b", text: "stream", isStreaming: true)),
            .bottom,
        ]
        let new: [TranscriptItem] = [
            .row(.text(id: "p", text: "page", isStreaming: false)),
            .row(.text(id: "a", text: "kept", isStreaming: false)),
            .row(.text(id: "b", text: "stream done", isStreaming: false)),
            .row(.text(id: "c", text: "next", isStreaming: true)),
            .bottom,
        ]
        #expect(MarkdownPrewarm.texts(new, TranscriptItemDiff.between(old, new)) == ["stream done", "page"])
    }

    @Test func itemsPickTheChangedRowsOnly() {
        let items: [TranscriptItem] = [
            .loadEarlier,
            .row(.text(id: "a", text: "old", isStreaming: false)),
            .row(.text(id: "b", text: "new", isStreaming: false)),
            .bottom,
        ]
        #expect(MarkdownPrewarm.rows(items, at: IndexSet([0, 2, 3])).map(\.id) == ["b"])
    }
}
