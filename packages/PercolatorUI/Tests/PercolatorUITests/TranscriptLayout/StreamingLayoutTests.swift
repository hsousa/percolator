import Foundation
import Testing
@testable import PercolatorUI

/// #738: a streaming reply re-lays out only its open tail block per flush, parsing only its tail; finished blocks keep
/// their pieces, and the finished reply's layout is the one a cold, non-streamed build makes.
@Suite(.timeLimit(.minutes(1))) struct StreamingLayoutTests {
    static let context = TranscriptLayoutContext(width: 700, bodySize: TranscriptType.designBodySize, linkingFiles: false)

    /// Prose, a table, a fenced code block, then prose: every kind a later block finishes.
    static let reply = """
        Intro paragraph with **bold** words.

        | name | value |
        |------|-------|
        | a    | `1`   |

        ```swift
        let a = 1
        ```

        - first item
        - second item

        Closing words here.
        """

    static func layout(_ text: String, streaming: Bool, version: Int, pieces: TranscriptPieceCache) -> RowLayout? {
        TranscriptLayoutBuilder.layout(.text(id: "r", text: text, isStreaming: streaming), version: version,
                                       context: context, pieces: pieces, markdown: MarkdownBlockCache(countLimit: 10))
    }

    /// Every prefix of `text`, one character per flush.
    static func flushes(_ text: String) -> [String] {
        (1 ... text.count).map { String(text.prefix($0)) }
    }

    struct Same: Equatable {
        let keys: [TranscriptPieceCache.Key]
        let origins: [CGPoint]
        let height: Double
        let regions: [AccessibleRegion]

        init(_ row: RowLayout) {
            keys = row.pieceKeys
            origins = row.pieces.map(\.origin)
            height = row.height
            regions = row.regions
        }
    }

    /// Each flush lays out at most one piece: the open tail block. A block that finished (the table, the closed code
    /// block, a list item) is never laid out again, by a later flush or by the finish.
    @Test func eachFlushLaysOutOnlyTheTailBlock() throws {
        let pieces = TranscriptPieceCache()
        var version = 0
        for text in Self.flushes(Self.reply) {
            version += 1
            let before = pieces.builds
            let row = try #require(Self.layout(text, streaming: true, version: version, pieces: pieces))
            let built = pieces.builds - before
            // One block: a code block's Wrap states are two pieces (#859).
            #expect(built <= 2, "flush \(version) (\(text.suffix(12).debugDescription)) laid out \(built) pieces")
            if built == 1 { #expect(row.pieceKeys.last.map { pieces.contains($0) } == true) }
        }
        let before = pieces.builds
        _ = try #require(Self.layout(Self.reply, streaming: false, version: version + 1, pieces: pieces))
        #expect(pieces.builds == before, "the finished reply reuses every streamed piece")
    }

    /// A table and a code block, once finished, keep their pieces through every later flush.
    @Test func finishedTableAndCodeAreNeverLaidOutAgain() throws {
        let pieces = TranscriptPieceCache()
        let finishedAt = try #require(Self.reply.range(of: "```\n")).upperBound
        let head = String(Self.reply[..<finishedAt])
        _ = Self.layout(head, streaming: true, version: 1, pieces: pieces)
        let row = try #require(Self.layout(head, streaming: true, version: 2, pieces: pieces))
        let finished = Set(row.pieceKeys.filter {
            switch $0.source {
            case .table, .code: true
            case .prose, .secondaryProse: false
            }
        })
        // The table and the code block's scrolling and wrapped pieces (#859).
        #expect(finished.count == 3)
        guard case .code(_, _, highlighted: true, _) = finished.first(where: { if case .code = $0.source { true } else { false } })?.source
        else {
            Issue.record("a code block whose fence closed highlights")
            return
        }
        var version = 2
        for text in Self.flushes(Self.reply).dropFirst(head.count) {
            version += 1
            let row = try #require(Self.layout(text, streaming: true, version: version, pieces: pieces))
            #expect(finished.isSubset(of: Set(row.pieceKeys)), "flush \(version): a finished block changed")
        }
        let done = try #require(Self.layout(Self.reply, streaming: false, version: version + 1, pieces: pieces))
        #expect(finished.isSubset(of: Set(done.pieceKeys)))
    }

    /// The streamed reply, finished, lays out exactly as a cold non-streamed build of its text; the streaming layout of
    /// the complete text already does (no open block left at its end).
    @Test func theFinalLayoutEqualsTheNonStreamedLayout() throws {
        let pieces = TranscriptPieceCache()
        var version = 0
        var last: RowLayout?
        for text in Self.flushes(Self.reply) {
            version += 1
            last = Self.layout(text, streaming: true, version: version, pieces: pieces)
        }
        let streamed = try #require(last)
        let finished = try #require(Self.layout(Self.reply, streaming: false, version: version + 1, pieces: pieces))
        let cold = try #require(Self.layout(Self.reply, streaming: false, version: 1, pieces: TranscriptPieceCache()))
        #expect(Same(finished) == Same(cold))
        #expect(Same(streamed) == Same(cold))
    }

    /// Per flush only the tail after the last block boundary is parsed, not the whole reply.
    @Test func aFlushParsesOnlyTheTail() throws {
        let pieces = TranscriptPieceCache()
        let long = (1 ... 40).map { "Paragraph \($0) of the streamed reply." }.joined(separator: "\n\n")
        _ = Self.layout(long, streaming: true, version: 1, pieces: pieces)
        _ = Self.layout(long + " More", streaming: true, version: 2, pieces: pieces)
        let tail = try #require(pieces.lastTailLength(of: "r"))
        #expect(tail < 60, "parsed \(tail) of \(long.utf8.count) bytes")
    }

    /// A finished reply drops its streaming parser; another row's stays. A stale streaming build landing after the
    /// finish (two versions build at once) lays out its text and may make a parser, which the next retain drops (the
    /// finished layout uses none). A reply that streams again gets a parser again.
    @Test func aFinishedReplyDropsItsParser() throws {
        let pieces = TranscriptPieceCache()
        _ = Self.layout("Some", streaming: true, version: 1, pieces: pieces)
        _ = TranscriptLayoutBuilder.layout(.text(id: "other", text: "Other", isStreaming: true), version: 1,
                                           context: Self.context, pieces: pieces)
        #expect(pieces.streamCount == 2)
        let finished = try #require(Self.layout("Some text", streaming: false, version: 3, pieces: pieces))
        #expect(pieces.streamCount == 1)
        #expect(finished.streams.isEmpty)
        let stale = try #require(Self.layout("Some te", streaming: true, version: 2, pieces: pieces))
        #expect(stale.streams == ["r"])
        let cold = try #require(Self.layout("Some te", streaming: true, version: 1, pieces: TranscriptPieceCache()))
        #expect(Same(stale) == Same(cold), "it still lays out its text")
        pieces.retain(Set(finished.pieceKeys), rows: ["other"])
        #expect(pieces.streamCount == 1 && pieces.lastTailLength(of: "r") == nil)
        _ = Self.layout("Some text again", streaming: true, version: 4, pieces: pieces)
        #expect(pieces.lastTailLength(of: "r") != nil, "streaming again parses incrementally again")
    }

    /// A stale build of an older version (shorter: a prefix of what the parser has seen) parses on its own and leaves
    /// the row's parser where the newest version left it.
    @Test func aStaleOlderVersionLeavesTheParser() throws {
        let pieces = TranscriptPieceCache()
        let long = (1 ... 40).map { "Paragraph \($0) of the streamed reply." }.joined(separator: "\n\n")
        _ = Self.layout(long, streaming: true, version: 1, pieces: pieces)
        _ = Self.layout(long + " More", streaming: true, version: 3, pieces: pieces)
        let tail = try #require(pieces.lastTailLength(of: "r"))
        let older = String(long.dropLast(12))
        let stale = try #require(Self.layout(older, streaming: true, version: 2, pieces: pieces))
        #expect(pieces.lastTailLength(of: "r") == tail, "the shared parser was not reset")
        let cold = try #require(Self.layout(older, streaming: true, version: 1, pieces: TranscriptPieceCache()))
        #expect(Same(stale) == Same(cold))
    }

    /// A subagent's streaming reply nested in a tool row: the tool row's layout names its parser.
    @Test func aNestedStreamingReplysParserIsNamedByItsToolRow() throws {
        let child = TranscriptRow.text(id: "c", text: "Child reply", isStreaming: true)
        let tool = ToolRow(id: "s", name: "Task", input: .object(["description": .string("review")]), result: nil,
                           children: [child], activity: nil)
        let pieces = TranscriptPieceCache()
        let row = TranscriptLayoutBuilder.layout(.tool(tool), version: 1, context: Self.context, pieces: pieces)
        #expect(row.streams == ["c"])
        #expect(pieces.lastTailLength(of: "c") != nil)
    }

    /// File links are rewritten only once a reply finishes (`TranscriptFileLinks`, never streaming): the finish lays
    /// out again just the blocks that link a file; the rest keep their streamed pieces.
    @Test func finishingRelaysOutOnlyBlocksThatLinkFiles() throws {
        let context = TranscriptLayoutContext(width: 700, bodySize: TranscriptType.designBodySize, linkingFiles: true)
        let text = "Intro paragraph.\n\n| a |\n|---|\n| 1 |\n\nSee `Sources/Main.swift` for it."
        let pieces = TranscriptPieceCache()
        func layout(_ text: String, streaming: Bool, version: Int) -> RowLayout? {
            TranscriptLayoutBuilder.layout(.text(id: "r", text: text, isStreaming: streaming), version: version,
                                           context: context, pieces: pieces, markdown: MarkdownBlockCache(countLimit: 10))
        }
        let streamed = try #require(layout(text, streaming: true, version: 1))
        let before = pieces.builds
        let finished = try #require(layout(text, streaming: false, version: 2))
        #expect(pieces.builds - before == 1, "only the paragraph with the path")
        #expect(Array(finished.pieceKeys.prefix(2)) == Array(streamed.pieceKeys.prefix(2)))
        #expect(finished.pieceKeys.last != streamed.pieceKeys.last)
    }

    /// Sweeping keeps the parsers of kept rows only; closing drops all.
    @Test func sweepingDropsParsersOfRowsNotKept() {
        let pieces = TranscriptPieceCache()
        _ = Self.layout("Some", streaming: true, version: 1, pieces: pieces)
        _ = TranscriptLayoutBuilder.layout(.text(id: "gone", text: "Gone", isStreaming: true), version: 1,
                                           context: Self.context, pieces: pieces)
        pieces.retain([], rows: ["r"])
        #expect(pieces.streamCount == 1)
        #expect(pieces.lastTailLength(of: "gone") == nil)
        pieces.retain([], rows: [])
        #expect(pieces.streamCount == 0)
    }

    /// A text that doesn't extend the last one (an older version building late, a replaced reply) starts its parse over
    /// and still lays out as a full parse of it would.
    @Test func aTextThatDoesNotExtendTheLastStartsOver() throws {
        let pieces = TranscriptPieceCache()
        let first = "First paragraph.\n\nSecond paragraph grows"
        _ = Self.layout(first, streaming: true, version: 2, pieces: pieces)
        let other = "Another reply.\n\n- a list"
        let row = try #require(Self.layout(other, streaming: true, version: 3, pieces: pieces))
        let cold = try #require(Self.layout(other, streaming: true, version: 1, pieces: TranscriptPieceCache()))
        #expect(Same(row) == Same(cold))
        let older = try #require(Self.layout("First paragraph.\n\nSec", streaming: true, version: 1, pieces: pieces))
        let coldOlder = try #require(Self.layout("First paragraph.\n\nSec", streaming: true, version: 1,
                                                 pieces: TranscriptPieceCache()))
        #expect(Same(older) == Same(coldOlder))
    }

    /// A streaming code block stays plain while its fence is open, including a closing fence still on its line;
    /// it highlights once the fence's line ends.
    @Test func codeHighlightsOnceItsFenceCloses() throws {
        func highlighted(_ text: String) throws -> Bool {
            let row = try #require(Self.layout(text, streaming: true, version: 1, pieces: TranscriptPieceCache()))
            for key in row.pieceKeys { if case .code(_, _, let highlighted, _) = key.source { return highlighted } }
            Issue.record("no code block in \(text.debugDescription)")
            return false
        }
        #expect(try !highlighted("Text\n\n```swi"), "a fence opening on the line being written")
        #expect(try !highlighted("```swift\nlet a = 1"))
        #expect(try !highlighted("> ```swift\n> let a = 1\n> let b"), "a quoted fence: plain while it is last")
        #expect(try !highlighted("> ```swift\n> let a = 1\n> ```\n"), "a quoted closer the scan doesn't see")
        #expect(try !highlighted("```swift\nlet a = 1\n    ```\nlet b"), "a closer indented 4+ spaces is code")
        #expect(try highlighted("```swift\nlet a = 1\n```\n\n-"), "a held-back marker leaves the closed block last")
        #expect(try !highlighted("```swift\nlet a = 1\n```"))
        #expect(try highlighted("```swift\nlet a = 1\n```\n"))
        #expect(try highlighted("```swift\nlet a = 1\n```\n\nThen"))
    }
}
