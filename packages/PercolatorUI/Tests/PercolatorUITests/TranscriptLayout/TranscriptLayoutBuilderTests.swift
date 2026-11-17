import CoreText
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #732: rows -> layouts (ADR 0014). Only what is custom drawn so far lays out; every other row is nil (its SwiftUI cell).
@Suite(.timeLimit(.minutes(1))) struct TranscriptLayoutBuilderTests {
    static let context = TranscriptLayoutContext(width: 700, bodySize: 14, linkingFiles: false)

    static func layout(_ text: String, context: TranscriptLayoutContext = context) -> RowLayout? {
        TranscriptLayoutBuilder.layout(.text(id: "r", text: text, isStreaming: false), version: 1, context: context,
                                       pieces: TranscriptPieceCache())
    }

    @Test func aProseReplyLaysOutWithItsRowInsets() throws {
        let row = try #require(Self.layout("Hello there"))
        let piece = try #require(row.pieces.first)
        #expect(row.pieces.count == 1)
        #expect(Double(piece.origin.y) == TranscriptRowInsets.standard)
        #expect(row.height == TranscriptRowInsets.standard * 2 + piece.layout.height, "height == what is drawn")
        #expect(row.id == "r" && row.version == 1 && row.context == Self.context)
    }

    @Test func wrappedListItemLinesStartExactlyUnderTheItemText() throws {
        let long = String(repeating: "wrapping words ", count: 30)
        let row = try #require(Self.layout("- \(long)\n- short"))
        let item = try #require(row.pieces.first?.layout)
        let text = try #require(item.texts.first { $0.role == .body })
        let marker = try #require(item.texts.first { $0.role == .marker })
        let rows = Self.rows("- \(long)\n- short")
        let scale = ProseRows.scale(bodySize: 14)
        try #require(text.layout.lines.count > 1)
        #expect(Double(text.origin.x + text.layout.lines[1].origin.x) == rows[0].textX * scale, "hanging indent, exact")
        #expect(Double(text.origin.x + text.layout.lines[0].origin.x) == rows[0].textX * scale)
        let markerRight = Double(marker.origin.x) + marker.layout.lines[0].width
        #expect(abs(markerRight - (rows[0].leading + rows[0].markerColumn - AgentMarkdown.markerGap) * scale) < 0.001,
                "marker trailing-aligned in its column")
        #expect(marker.origin.y + marker.layout.lines[0].origin.y == text.origin.y + text.layout.lines[0].origin.y,
                "marker on the text's first baseline")
    }

    @Test func listItemsAreSpacedByTheirGap() throws {
        let row = try #require(Self.layout("- one\n- two"))
        try #require(row.pieces.count == 2, "one piece per prose row")
        let first = row.pieces[0], second = row.pieces[1]
        let space = TranscriptType.space(.item, bodySize: 14)
        #expect(abs(Double(second.origin.y) - (Double(first.origin.y) + first.layout.height + space)) < 0.001)
    }

    @Test func aQuoteDrawsItsBarBesideTheRow() throws {
        let row = try #require(Self.layout("> quoted words"))
        let bar = try #require(row.pieces.first?.layout.quoteBar)
        #expect(Double(bar.minX) == Self.rows("> quoted words")[0].quoteBar! * ProseRows.scale(bodySize: 14))
        #expect(Double(bar.width) == AgentMarkdown.quoteBarWidth)
        #expect(Double(bar.height) == row.pieces[0].layout.height)
    }

    @Test func proseStopsAtItsReadableWidth() throws {
        let wide = TranscriptLayoutContext(width: 2000, bodySize: 14, linkingFiles: false)
        let row = try #require(Self.layout(String(repeating: "word ", count: 400), context: wide))
        let text = try #require(row.pieces.first?.layout.texts.first)
        #expect(text.layout.lines.allSatisfy { $0.width <= TranscriptType.proseWidth(bodySize: 14) + 0.5 })
    }

    @Test func rowsNotCustomDrawnYetAreNil() {
        let pieces = TranscriptPieceCache()
        let notice = TranscriptRow.notice(id: "n", .string("unrecognized"))
        #expect(TranscriptLayoutBuilder.layout(notice, version: 1, context: Self.context, pieces: pieces) == nil)
    }

    /// #739: a queued prompt is drawn (its Edit, Cancel and Send now are the table overlay's strip).
    @Test func aQueuedPromptLaysOutAsAQueuedBubble() throws {
        let prompt = QueuedPrompt(id: "q", text: "later", queuedAt: Date(timeIntervalSince1970: 0))
        let queued = TranscriptRow.queued(prompt, paused: false)
        let layout = try #require(TranscriptLayoutBuilder.layout(queued, version: 1, context: Self.context,
                                                                 pieces: TranscriptPieceCache()))
        let direct = PromptLayout.queued(prompt, paused: false, rowID: queued.id, version: 1, context: Self.context)
        #expect(layout.id == queued.id && layout.expansionID == "q" && layout.fadesIn)
        #expect(layout.height == direct.height)
    }

    @Test func aGrownReplyLaysOutOnlyItsNewPieces() {
        let pieces = TranscriptPieceCache()
        let context = Self.context
        _ = TranscriptLayoutBuilder.layout(.text(id: "r", text: "- a\n- b", isStreaming: true), version: 1, context: context,
                                           pieces: pieces)
        #expect(pieces.builds == 2)
        _ = TranscriptLayoutBuilder.layout(.text(id: "r", text: "- a\n- b\n- c", isStreaming: true), version: 2,
                                           context: context, pieces: pieces)
        #expect(pieces.builds == 3, "a and b reused, only c laid out")
        let wider = TranscriptLayoutContext(width: 600, bodySize: 14, linkingFiles: false)
        _ = TranscriptLayoutBuilder.layout(.text(id: "r", text: "- a\n- b\n- c", isStreaming: false), version: 3,
                                           context: wider, pieces: pieces)
        #expect(pieces.builds == 6, "another width lays every piece out again")
    }

    @Test func aFinishedReplyParsesThroughTheSharedCacheAndAStreamingOneDoesNot() {
        let cache = MarkdownBlockCache(countLimit: 10)
        let pieces = TranscriptPieceCache()
        _ = TranscriptLayoutBuilder.layout(.text(id: "r", text: "streaming", isStreaming: true), version: 1, context: Self.context,
                                           pieces: pieces, markdown: cache)
        #expect(cache.parses == 0, "tails would flood the cache")
        _ = TranscriptLayoutBuilder.layout(.text(id: "r", text: "done", isStreaming: false), version: 2, context: Self.context,
                                           pieces: pieces, markdown: cache)
        _ = TranscriptLayoutBuilder.layout(.text(id: "s", text: "done", isStreaming: false), version: 1, context: Self.context,
                                           pieces: pieces, markdown: cache)
        #expect(cache.parses == 1)
    }

    /// The row's height includes its message action strip (macOS top-level), as `RowHeightEstimator` does.
    @Test func aReplyLeavesRoomForItsActionStrip() throws {
        var context = Self.context
        let bare = try #require(Self.layout("Hello", context: context))
        context.actionStrip = RowHeightEstimator.messageStrip + 20
        let withStrip = try #require(Self.layout("Hello", context: context))
        #expect(withStrip.height == bare.height + context.actionStrip)
    }

    /// A streaming reply's open end is closed as the streaming render closes it: no literal `**` before the closer arrives.
    @Test func aStreamingReplysOpenSpansAreClosed() throws {
        let row = try #require(TranscriptLayoutBuilder.layout(
            .text(id: "r", text: "see **impor", isStreaming: true), version: 1, context: Self.context, pieces: TranscriptPieceCache()))
        let text = try #require(row.pieces.first?.layout.texts.first?.layout.string)
        #expect(text.string == "see impor")
        let font = text.attribute(TranscriptText.fontKey, at: 4, effectiveRange: nil) as! CTFont  // swiftlint:disable:this force_cast
        #expect(CTFontGetSymbolicTraits(font).contains(.traitBold))
    }

    /// Ordered markers use monospaced digits (as `ProseRowView`'s `.monospacedDigit()`), so `1.` and `8.` are one width.
    @Test func orderedMarkersHaveMonospacedDigits() throws {
        let fonts = TranscriptFonts.make(bodySize: 14)
        func width(_ marker: String, _ font: CTFont) -> Double {
            TextLayout(TranscriptText.plain(marker, font: font), x: 0, width: 999, lineSpacing: 0).lines[0].width
        }
        #expect(width("1.", fonts.marker) == width("8.", fonts.marker))
        #expect(width("1.", fonts.body) != width("8.", fonts.body), "proportional digits differ: the test can tell")
    }

    static func rows(_ text: String) -> [ProseRow] {
        guard case .prose(let rows)? = AgentMarkdown.parse(text, imageScheme: nil).first else { return [] }
        return rows
    }
}
