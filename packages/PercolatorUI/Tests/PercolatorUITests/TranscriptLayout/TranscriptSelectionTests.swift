import CoreGraphics
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #740: selection within one drawn reply: hit-testing to a caret, ranges across blocks, copied text, highlight rects.
@Suite(.timeLimit(.minutes(1))) struct TranscriptSelectionTests {
    static func reply(_ text: String, id: String = "r", width: Double = 700) throws -> RowLayout {
        let context = TranscriptLayoutContext(width: width, bodySize: TranscriptType.designBodySize, linkingFiles: false)
        return try #require(ProseBlockLayoutTests.layout(.text(id: id, text: text, isStreaming: false), context: context))
    }

    /// The map as a cell with everything open and nothing scrolled draws it.
    static func map(_ row: RowLayout, expansion: Expansion = [:], expanded: Bool = false,
                    scroll: @escaping (ClipSlot) -> Double = { _ in 0 }) -> RowTextMap {
        let geometry = FoldGeometry(folds: row.folds, expansion: expansion)
        return RowTextMap(row, geometry: geometry, isShown: { piece in
            if piece.expandedOnly { return expanded }
            if piece.collapsedOnly { return !expanded }
            return !geometry.hides(top: piece.origin.y, bottom: piece.origin.y + piece.layout.height)
        }, scroll: scroll)
    }

    static func position(_ text: Int, _ offset: Int) -> TranscriptTextPosition {
        TranscriptTextPosition(row: "r", text: text, offset: offset)
    }

    /// The middle of character `offset` of shown text `index`, in row coordinates.
    static func point(in map: RowTextMap, text index: Int, offset: Int) throws -> CGPoint {
        let shown = try #require(map.shown.first { $0.index == index })
        let rect = try #require(shown.text.layout.rects(for: NSRange(location: offset, length: 1)).first)
        return CGPoint(x: shown.origin.x + rect.midX, y: shown.origin.y + rect.midY)
    }

    // MARK: Hit-testing

    @Test func aPointOnACharacterHitsItsIndex() throws {
        let map = Self.map(try Self.reply("Hello world"))
        let point = try Self.point(in: map, text: 0, offset: 6)
        // The left half of "w" is before it, the right half after it.
        #expect(map.position(at: CGPoint(x: point.x - 1, y: point.y)) == Self.position(0, 6))
        #expect(map.position(at: CGPoint(x: point.x + 2, y: point.y)) == Self.position(0, 7))
    }

    @Test func pointsAboveBetweenAndBelowTheTextsSnapToTheirEnds() throws {
        let map = Self.map(try Self.reply("First\n\n```\nSecond\n```"))
        try #require(map.shown.count == 2)
        let first = map.shown[0], second = map.shown[1]
        #expect(map.position(at: CGPoint(x: 5, y: first.top - 2)) == Self.position(0, 0))
        // In the gap between the blocks: the start of the next.
        #expect(map.position(at: CGPoint(x: 5, y: (first.bottom + second.top) / 2)) == Self.position(1, 0))
        #expect(map.position(at: CGPoint(x: 5, y: second.bottom + 50)) == Self.position(1, 6))
        // Past a line's end: the line's end.
        #expect(map.position(at: CGPoint(x: 600, y: (first.top + first.bottom) / 2)) == Self.position(0, 5))
    }

    @Test func aTableCellIsHitByItsColumn() throws {
        let map = Self.map(try Self.reply("| left | right |\n|---|---|\n| one | two |"))
        let strings = map.texts.map(\.layout.string.string)
        #expect(strings == ["left", "right", "one", "two"])
        let point = try Self.point(in: map, text: 3, offset: 1)
        #expect(map.position(at: CGPoint(x: point.x - 1, y: point.y)) == Self.position(3, 1))
    }

    @Test func aScrolledClipHitsWhatDrawsUnderThePoint() throws {
        let code = String(repeating: "abcdefghij", count: 30)
        let row = try Self.reply("```\n\(code)\n```", width: 300)
        let plain = Self.map(row)
        let scrolled = Self.map(row, scroll: { _ in 200 })
        let shown = try #require(plain.shown.first)
        #expect(shown.text.clip != nil)
        let y = (shown.top + shown.bottom) / 2
        let atRest = try #require(plain.position(at: CGPoint(x: 100, y: y)))
        let moved = try #require(scrolled.position(at: CGPoint(x: 100, y: y)))
        let advance = 200 / (shown.text.layout.lines[0].width / Double(code.utf16.count))
        #expect(abs(Double(moved.offset - atRest.offset) - advance) <= 1)
    }

    // MARK: Copied text

    @Test func aRangeAcrossBlocksCopiesWithSeparators() throws {
        let row = try Self.reply("""
            Intro `code` here.

            - one
            - two

            ```swift
            let x = 1
            ```

            | a | b |
            |---|---|
            | 1 | 2 |

            > quoted
            """)
        let map = Self.map(row)
        let all = try #require(map.all())
        // The list marker as drawn, before its item.
        let one = try #require(map.texts.firstIndex { $0.layout.string.string == "one" })
        let bullet = map.texts[one - 1].layout.string.string
        #expect(map.string(for: all) == """
            Intro code here.

            \(bullet) one
            \(bullet) two

            let x = 1

            a\tb
            1\t2

            quoted
            """)
    }

    @Test func aPartialRangeCopiesOnlyWhatItCovers() throws {
        let map = Self.map(try Self.reply("Hello world\n\n```\nSecond block\n```"))
        #expect(map.string(for: TranscriptSelection(Self.position(0, 6), Self.position(1, 6))) == "world\n\nSecond")
        // Backwards is the same range.
        #expect(map.string(for: TranscriptSelection(Self.position(1, 6), Self.position(0, 6))) == "world\n\nSecond")
        #expect(map.string(for: TranscriptSelection(Self.position(0, 2), Self.position(0, 2))) == "")
    }

    /// Adjacent paragraphs are one text (ADR 0010): a range over both copies their text as drawn, one blank line apart.
    @Test func adjacentParagraphsCopyAsOneText() throws {
        let map = Self.map(try Self.reply("Hello world\n\nSecond block"))
        try #require(map.texts.count == 1)
        let all = try #require(map.all())
        #expect(map.string(for: all) == "Hello world\n\nSecond block")
    }

    @Test func aCodeBlocksLanguageLabelIsNeverSelected() throws {
        let map = Self.map(try Self.reply("```swift\nlet x = 1\n```"))
        // `texts` lists every state of the block (#859); `shown` the one that draws.
        #expect(map.shown.map { $0.text.layout.string.string } == ["let x = 1"])
    }

    @Test func aSelectionOfAnotherRowCopiesNothing() throws {
        let map = Self.map(try Self.reply("Hello"))
        let other = TranscriptSelection(TranscriptTextPosition(row: "x", text: 0, offset: 0),
                                        TranscriptTextPosition(row: "x", text: 0, offset: 5))
        #expect(map.string(for: other).isEmpty)
        #expect(map.rects(for: other).isEmpty)
    }

    // MARK: Granularity

    @Test func doubleClickSelectsTheWordTripleClickTheParagraph() throws {
        let map = Self.map(try Self.reply("alpha beta-gamma, delta"))
        let word = map.expand(Self.position(0, 7), by: .word)
        #expect(map.string(for: word) == "beta")
        let paragraph = map.expand(Self.position(0, 7), by: .paragraph)
        #expect(map.string(for: paragraph) == "alpha beta-gamma, delta")
        // On punctuation: that character.
        #expect(map.string(for: map.expand(Self.position(0, 16), by: .word)) == ",")
        #expect(map.expand(Self.position(0, 7), by: .character).isEmpty)
    }

    @Test func aWordDragKeepsTheAnchorWordAndGrowsByWords() throws {
        let map = Self.map(try Self.reply("one two three four"))
        let anchor = map.expand(Self.position(0, 5), by: .word)
        let forward = map.extend(anchor, to: Self.position(0, 15), by: .word)
        #expect(map.string(for: forward) == "two three four")
        let backward = map.extend(anchor, to: Self.position(0, 1), by: .word)
        #expect(map.string(for: backward) == "one two")
        #expect(backward.anchor == Self.position(0, 7))
    }

    @Test func clickCountsMapToGranularity() {
        #expect(SelectionGranularity(clickCount: 1) == .character)
        #expect(SelectionGranularity(clickCount: 2) == .word)
        #expect(SelectionGranularity(clickCount: 3) == .paragraph)
        #expect(SelectionGranularity(clickCount: 4) == .paragraph)
    }

    // MARK: Highlight

    @Test func theHighlightCoversEachSelectedLine() throws {
        let map = Self.map(try Self.reply("First\n\n```\nSecond\n```"))
        let rects = map.rects(for: TranscriptSelection(Self.position(0, 2), Self.position(1, 3)))
        try #require(rects.count == 2 && map.shown.count == 2)
        #expect(abs(rects[0].minY - map.shown[0].top) < 0.5)
        #expect(abs(rects[1].minY - map.shown[1].top) < 0.5)
        #expect(rects[0].width > 0 && rects[1].width > 0)
    }

    @Test func aFoldedAwayTextHasNoHighlightAndCopiesNothing() throws {
        let row = TranscriptLayoutBuilder.layout(.thinking(id: "r", text: "a thought\n\nthen more", isStreaming: false),
                                                              version: 1, context: ProseBlockLayoutTests.context,
                                                              pieces: TranscriptPieceCache(),
                                                              markdown: MarkdownBlockCache(countLimit: 5))
        let selection = TranscriptSelection(Self.position(0, 0), Self.position(0, 9))
        let collapsed = Self.map(row)
        // The label is chrome: only the thought is selectable, and it shows only expanded.
        #expect(collapsed.texts.map(\.layout.string.string) == ["a thought\n\nthen more"])
        #expect(collapsed.shown.isEmpty)
        #expect(collapsed.rects(for: selection).isEmpty)
        #expect(collapsed.string(for: selection).isEmpty)
        #expect(collapsed.all() == nil)
        #expect(collapsed.position(at: .zero) == nil)
        let expanded = Self.map(row, expanded: true)
        #expect(expanded.string(for: selection) == "a thought")
        #expect(expanded.rects(for: selection).count == 1)
    }

    @Test func aScrolledClipsHighlightStaysInsideItsFrame() throws {
        let code = String(repeating: "abcdefghij", count: 30)
        let row = try Self.reply("```\n\(code)\n```", width: 300)
        let map = Self.map(row, scroll: { _ in 200 })
        let shown = try #require(map.shown.first)
        let rects = map.rects(for: TranscriptSelection(Self.position(0, 0), Self.position(0, code.utf16.count)))
        #expect(rects.count == 1)
        #expect(rects.allSatisfy { shown.visible.contains($0) })
    }

    /// A clip's highlight is in its content's coordinates (it scrolls with the content); the row's own texts' in the row's.
    @Test func highlightsSplitBetweenTheRowAndItsClips() throws {
        let code = String(repeating: "abcdefghij", count: 30)
        let row = try Self.reply("Intro\n\n```\n\(code)\n```", width: 300)
        let map = Self.map(row, scroll: { _ in 200 })
        // The intro, the scrolling code (in its clip) and its wrapped twin (#859, folded away).
        try #require(map.texts.count == 3)
        let all = try #require(map.all())
        let highlights = map.highlights(for: all)
        #expect(highlights.row.count == 1)
        try #require(highlights.clips.count == 1)
        let clip = highlights.clips[0]
        #expect(clip.slot == map.texts[1].clip)
        // Unscrolled, from the content's own text origin: the whole line, wider than the frame.
        let rect = try #require(clip.rects.first)
        #expect(abs(rect.minX - map.texts[1].origin.x) < 0.5)
        #expect(rect.width > clip.slot.rect.width)
        #expect(map.highlights(for: TranscriptSelection(Self.position(0, 1), Self.position(0, 1))).row.isEmpty)
    }

    /// A wide table's cells all draw in its one clip: one entry holding every selected cell's rects.
    @Test func aWideTablesCellsShareTheirClipsHighlight() throws {
        let words = (0..<10).map { "column\($0)unbreakable" }
        let header = "| " + words.joined(separator: " | ") + " |"
        let row = try Self.reply(header + "\n|" + String(repeating: "---|", count: words.count) + "\n" + header, width: 300)
        let map = Self.map(row)
        let all = try #require(map.all())
        let highlights = map.highlights(for: all)
        #expect(highlights.row.isEmpty)
        try #require(highlights.clips.count == 1)
        #expect(highlights.clips[0].rects.count == 20)
    }

    /// A piece shown only in one fold state (a tool output's Show more / Show less) shows per that fold.
    @Test func aPieceShownPerAFoldFollowsIt() throws {
        let reply = try Self.reply("Hello")
        let piece = try #require(reply.pieces.first)
        var shownWhen = piece
        shownWhen.shownWhen = FoldCondition(key: "out", expanded: true)
        var layout = RowLayout(id: "r", version: 0, context: reply.context, pieces: [shownWhen], height: reply.height)
        layout.folds = [Fold(key: "out", expandsByDefault: false, start: reply.height, end: reply.height, toggle: .zero)]
        #expect(!layout.shows(shownWhen, in: [:]), "the fold's default: collapsed")
        #expect(layout.shows(shownWhen, in: ["out": true]))
        #expect(RowTextMap(layout, expansion: ["out": true]).shown.count == 1)
    }

    /// The settled map (a row off screen) shows what the row's expansion shows.
    @Test func theSettledMapFollowsTheExpansion() throws {
        let row = TranscriptLayoutBuilder.layout(.thinking(id: "r", text: "a thought\n\nthen more", isStreaming: false),
                                                              version: 1, context: ProseBlockLayoutTests.context,
                                                              pieces: TranscriptPieceCache(),
                                                              markdown: MarkdownBlockCache(countLimit: 5))
        #expect(RowTextMap(row, expansion: [:]).shown.isEmpty)
        #expect(RowTextMap(row, expansion: [row.expansionID: true]).shown.map(\.index) == [0])
    }

    // MARK: Streaming

    @Test func aSelectionPastAShorterTextIsClamped() throws {
        let map = Self.map(try Self.reply("Short"))
        let selection = TranscriptSelection(Self.position(0, 2), Self.position(4, 40))
        #expect(map.clamped(Self.position(4, 40)) == Self.position(0, 5))
        #expect(map.clamped(Self.position(0, -3)) == Self.position(0, 0))
        #expect(map.string(for: selection) == "ort")
    }
}
