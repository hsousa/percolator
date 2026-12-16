import CoreText
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI
#if os(macOS)
import AppKit
#endif

/// #734: the rest of an agent reply's blocks (rules, file images) and thinking rows on the layout core (ADR 0014).
@Suite(.timeLimit(.minutes(1))) struct ProseBlockLayoutTests {
    static let context = TranscriptLayoutContext(width: 700, bodySize: TranscriptType.designBodySize, linkingFiles: false)
    static let linking = TranscriptLayoutContext(width: 700, bodySize: TranscriptType.designBodySize, linkingFiles: true)

    static func layout(_ row: TranscriptRow, context: TranscriptLayoutContext = context) -> RowLayout? {
        TranscriptLayoutBuilder.layout(row, version: 1, context: context, pieces: TranscriptPieceCache(), markdown: MarkdownBlockCache(countLimit: 50))
    }

    static func reply(_ text: String, context: TranscriptLayoutContext = context) -> RowLayout? {
        layout(.text(id: "r", text: text, isStreaming: false), context: context)
    }

    static func bottom(_ piece: RowLayout.PlacedPiece) -> Double { Double(piece.origin.y) + piece.layout.height }

    // MARK: Rules

    /// A thematic break is a 1 pt line across the row, `Spacing.m` from the blocks around it (`AgentMarkdownBlocks`).
    @Test func aRuleIsALineAcrossTheRowSpacedLikeABlock() throws {
        let row = try #require(Self.reply("above\n\n---\n\nbelow"))
        try #require(row.pieces.count == 3)
        let rule = row.pieces[1]
        #expect(rule.layout.texts.isEmpty)
        #expect(rule.layout.decorations == [.rule(CGRect(x: 0, y: 0, width: 700, height: 1))])
        #expect(rule.layout.height == 1)
        #expect(Double(rule.origin.y) == Self.bottom(row.pieces[0]) + Double(Spacing.m))
        #expect(Double(row.pieces[2].origin.y) == Self.bottom(rule) + Double(Spacing.m))
        #expect(row.height == Self.bottom(row.pieces[2]))
    }

    // MARK: File images

    /// A file image (`linkingFiles`) holds a slot at the fixed thumbnail height across the row, its path and caption for
    /// the cell to fetch and name.
    @Test func aFileImageHoldsAThumbnailSlot() throws {
        let row = try #require(Self.reply("Look:\n\n![shot](/tmp/a.png)\n\nDone", context: Self.linking))
        try #require(row.pieces.count == 3)
        let image = row.pieces[1]
        let slot = InlineImageSlot(rect: CGRect(x: 0, y: 0, width: 700, height: InlineImageMetrics.thumbnailHeight),
                                   path: "/tmp/a.png", caption: "shot")
        #expect(image.layout.decorations == [.image(slot)])
        #expect(image.layout.height == InlineImageMetrics.thumbnailHeight)
        #expect(Double(image.origin.y) == Self.bottom(row.pieces[0]) + Double(Spacing.m))
        #expect(Double(row.pieces[2].origin.y) == Self.bottom(image) + Double(Spacing.m))
    }

    /// Without file linking the image is prose (its caption), as the SwiftUI path draws it.
    @Test func withoutFileLinkingAnImageIsItsCaption() throws {
        let row = try #require(Self.reply("![shot](/tmp/a.png)"))
        try #require(row.pieces.count == 1)
        #expect(!row.pieces[0].layout.decorations.contains { if case .chevron = $0 { true } else { false } })
        #expect(row.pieces[0].layout.texts.first?.layout.string.string == "shot")
    }

    /// An image reads as its caption, else its file name.
    @Test func anImageSlotIsNamedByItsCaptionElseItsFile() {
        let rect = CGRect(x: 0, y: 0, width: 10, height: 10)
        #expect(InlineImageSlot(rect: rect, path: "/tmp/shots/a.png", caption: "shot").name == "shot")
        #expect(InlineImageSlot(rect: rect, path: "/tmp/shots/a.png", caption: "").name == "a.png")
        #expect(InlineImageSlot(rect: rect, path: nil, caption: nil).name == "")
    }

    /// Consecutive file images are one slot each.
    @Test func consecutiveFileImagesAreEachASlot() throws {
        let row = try #require(Self.reply("![a](a.png)\n![b](b.png)", context: Self.linking))
        #expect(row.pieces.map(\.layout.decorations) == [
            [.image(InlineImageSlot(rect: CGRect(x: 0, y: 0, width: 700, height: InlineImageMetrics.thumbnailHeight), path: "a.png", caption: "a"))],
            [.image(InlineImageSlot(rect: CGRect(x: 0, y: 0, width: 700, height: InlineImageMetrics.thumbnailHeight), path: "b.png", caption: "b"))],
        ])
    }

    // MARK: Thinking

    static func thinking(_ text: String, streaming: Bool = false) -> RowLayout? {
        layout(.thinking(id: "t", text: text, isStreaming: streaming))
    }

    /// A thought lays out both states: collapsed is its label line alone, expanded adds the thought
    /// under it. The label and chevron are the toggle.
    @Test func aThoughtLaysOutCollapsedAndExpanded() throws {
        let row = try #require(Self.thinking("I should read the file first.\n\nThen edit it."))
        let collapsed = try #require(row.collapsedHeight)
        let label = try #require(row.pieces.first)
        let labelText = try #require(label.layout.texts.first)
        #expect(labelText.layout.string.string == "Thought")
        #expect(!label.expandedOnly)
        #expect(Double(label.origin.y) == 0, "no vertical inset")
        #expect(collapsed == label.layout.height)
        #expect(row.height(expanded: false) == collapsed)

        let body = try #require(row.pieces.last)
        #expect(row.pieces.count == 2 && body.expandedOnly)
        #expect(Double(body.origin.y) == Self.bottom(label) + Double(Spacing.s))
        let thought = try #require(body.layout.texts.first)
        #expect(thought.layout.string.string == "I should read the file first.\n\nThen edit it.")
        #expect(Double(thought.origin.x) == LineGeometry(context: Self.context).textX, "the thought sits under its label, every line")
        #expect(thought.layout.lines.allSatisfy { $0.origin.x == 0 })
        #expect(body.layout.decorations == [.thoughtBar(CGRect(x: (LineGeometry(context: Self.context).slot - 2) / 2, y: 0, width: 2,
                                                              height: body.layout.height))])
        #expect(row.height == Self.bottom(body))
        #expect(row.height(expanded: true) == row.height)

        let toggle = try #require(row.toggle)
        let chevron = try #require(label.layout.decorations.compactMap { if case .chevron(let rect) = $0 { rect } else { nil } }.first)
        #expect(toggle.contains(CGPoint(x: 1, y: Double(label.origin.y) + 1)))
        #expect(toggle.contains(CGPoint(x: Double(chevron.midX), y: Double(label.origin.y) + Double(chevron.midY))))
        #expect(Double(chevron.minX) == LineGeometry(context: Self.context).textX + labelText.layout.lines[0].width + Double(Spacing.s))
        #expect(!toggle.contains(CGPoint(x: 1, y: Double(body.origin.y) + 1)), "the thought itself selects, it doesn't toggle")
    }

    /// A thought's text wraps at the row width less its indent (no prose width cap, as `ThinkingLine`).
    @Test func aLongThoughtWrapsAtTheRowWidth() throws {
        let wide = TranscriptLayoutContext(width: 1000, bodySize: TranscriptType.designBodySize, linkingFiles: false)
        let row = try #require(Self.layout(.thinking(id: "t", text: String(repeating: "considering options ", count: 60),
                                                     isStreaming: false), context: wide))
        let thought = try #require(row.pieces.last?.layout.texts.first?.layout)
        try #require(thought.lines.count > 1)
        // Inked width: a wrapped line's trailing space hangs past the edge, as it does in any text view.
        let widest = thought.lines.map { $0.width - CTLineGetTrailingWhitespaceWidth($0.line) }.max() ?? 0
        #expect(widest <= 1000 - LineGeometry(context: Self.context).textX + 0.5)
        #expect(widest > TranscriptType.proseWidth(bodySize: TranscriptType.designBodySize), "not capped at the prose width")
    }

    /// A streaming thought reads Thinking…; a thought with no text (signature only) is the label alone: no chevron,
    /// no toggle, one height.
    @Test func aStreamingAndAnEmptyThought() throws {
        let streaming = try #require(Self.thinking("so far\n\nand on", streaming: true))
        #expect(streaming.pieces.first?.layout.texts.first?.layout.string.string == "Thinking…")
        #expect(streaming.collapsedHeight != nil)

        let empty = try #require(Self.thinking(""))
        try #require(empty.pieces.count == 1)
        #expect(empty.collapsedHeight == nil && empty.toggle == nil)
        #expect(!empty.pieces[0].layout.decorations.contains { if case .chevron = $0 { true } else { false } })
        #expect(empty.height(expanded: true) == empty.height)
        #expect(empty.height == empty.pieces[0].layout.height)
    }

    /// #1291: a brief thought (one short paragraph: Claude's summaries) is its words, Markdown drawn, in the label's
    /// place: no toggle, one text region.
    @Test func aBriefThoughtIsItsWords() throws {
        let row = try #require(Self.thinking("Checking the **live** session."))
        #expect(row.collapsedHeight == nil && row.toggle == nil)
        #expect(row.pieces.count == 1)
        let line = try #require(row.pieces.first?.layout.texts.first?.layout)
        #expect(line.string.string == "Checking the live session.")
        #expect(row.regions.map(\.text) == ["Checking the live session."])
        #expect(row.regions.first?.id == ThinkingLayout.regionID("t"))
        // Still streaming it is Thinking…, so its words never show and then fold away as it grows.
        let streaming = try #require(Self.thinking("Checking the **live** session.", streaming: true))
        #expect(streaming.pieces.first?.layout.texts.first?.layout.string.string == "Thinking…")
        #expect(streaming.collapsedHeight != nil)
    }

    /// #1291: a thought of only headlines (Codex's summaries) is its headlines on one line in the label's place, streaming
    /// or not: no chevron, no toggle, no body.
    @Test(arguments: [false, true])
    func aHeadlineOnlyThoughtIsOneLineOfHeadlines(streaming: Bool) throws {
        let row = try #require(Self.thinking("**Refining head silhouette**\n\n**Scaling upper portrait**", streaming: streaming))
        try #require(row.pieces.count == 1)
        #expect(row.pieces[0].layout.texts.first?.layout.string.string == "Refining head silhouette · Scaling upper portrait")
        #expect(!row.pieces[0].layout.decorations.contains { if case .chevron = $0 { true } else { false } })
        #expect(row.collapsedHeight == nil && row.toggle == nil)
        #expect(row.height == row.pieces[0].layout.height)
        #expect(row.regions.map(\.text) == ["Refining head silhouette · Scaling upper portrait"])
    }

    /// Headlines longer than the row wrap rather than run off its edge.
    @Test func longHeadlinesWrapAtTheRowWidth() throws {
        let narrow = TranscriptLayoutContext(width: 200, bodySize: TranscriptType.designBodySize, linkingFiles: false)
        let row = try #require(Self.layout(.thinking(id: "t", text: "**Adjusting effect-line clearance**\n\n**Testing radial ray clearance**",
                                                     isStreaming: false), context: narrow))
        let line = try #require(row.pieces.first?.layout.texts.first?.layout)
        #expect(line.lines.count > 1)
        #expect(line.lines.allSatisfy { $0.width - CTLineGetTrailingWhitespaceWidth($0.line) <= 200.5 })
    }

    /// A prose thought draws its inline Markdown: the heading's `**` gone, its run bold.
    @Test func aProseThoughtDrawsItsMarkdown() throws {
        let row = try #require(Self.thinking("**Planning**\n\nRead the file first."))
        let thought = try #require(row.pieces.last?.layout.texts.first?.layout)
        #expect(thought.string.string == "Planning\n\nRead the file first.")
        let heading = try #require(thought.string.attribute(TranscriptText.fontKey, at: 0, effectiveRange: nil))
        let prose = try #require(thought.string.attribute(TranscriptText.fontKey, at: thought.string.length - 1, effectiveRange: nil))
        // swiftlint:disable:next force_cast
        #expect(CTFontGetSymbolicTraits(heading as! CTFont).contains(.traitBold))
        // swiftlint:disable:next force_cast
        #expect(!CTFontGetSymbolicTraits(prose as! CTFont).contains(.traitBold))
        #expect(row.regions.last?.text == "Planning\n\nRead the file first.")
    }

    #if os(macOS)
    /// Fonts as `ThinkingLine` draws them: the label at `.callout`, the thought at `TranscriptType.thinking` (`.body`).
    @Test func thinkingFontsMatchTheirTextStyles() throws {
        let row = try #require(Self.thinking("thought\n\nmore"))
        func size(_ layout: TextLayout) -> Double {
            let font = layout.string.attribute(TranscriptText.fontKey, at: 0, effectiveRange: nil) as! CTFont  // swiftlint:disable:this force_cast
            return CTFontGetSize(font)
        }
        let label = try #require(row.pieces.first?.layout.texts.first?.layout)
        let thought = try #require(row.pieces.last?.layout.texts.first?.layout)
        #expect(size(label) == TranscriptType.thinkingLabelSize(bodySize: Self.context.bodySize))
        #expect(size(thought) == TranscriptType.thinkingSize(bodySize: Self.context.bodySize))
        #expect(thought.lines.count == 3)
        let roles = Set(row.pieces.flatMap(\.layout.texts).flatMap(\.layout.lines).flatMap(\.runs).map(\.role))
        #expect(roles == [.secondary])
    }
    #endif
}

/// #1338: no vertical insets.
extension ProseBlockLayoutTests {
    @Test func aThoughtsToggleAndRegionsStartAtZero() throws {
        let row = try #require(Self.thinking("I should read the file first.\n\nThen edit it."))
        let toggle = try #require(row.toggle)
        #expect(toggle.minY == 0)
        #expect(row.regions.first?.rect.minY == 0)
        #expect(row.collapsedHeight == row.pieces[0].layout.height)
    }
}
