import CoreGraphics
import CoreText
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #735: prompt bubbles, queued prompts and subagent prompts on the layout core (ADR 0014).
/// Equal up to layout float noise (CGFloat offsets of piece origins).
func near(_ lhs: Double, _ rhs: Double) -> Bool { abs(lhs - rhs) < 0.001 }

@Suite(.timeLimit(.minutes(1))) struct PromptRowLayoutTests {
    typealias Metrics = PromptBubbleMetrics
    static let context = TranscriptLayoutContext(width: 700, bodySize: TranscriptType.designBodySize, linkingFiles: false)

    static func layout(_ row: TranscriptRow, context: TranscriptLayoutContext = context) throws -> RowLayout {
        return TranscriptLayoutBuilder.layout(row, version: 1, context: context, pieces: TranscriptPieceCache())
    }

    static func prompt(_ text: String, attachments: [PromptAttachment]? = nil) -> TranscriptRow {
        .prompt(UserMessage(id: "p", text: text, parentToolUseID: nil, attachments: attachments))
    }

    static func attachment(_ number: Int, kind: AttachmentKind = .image, info: Bool = true) -> PromptAttachment {
        let id = AttachmentID(hashing: Data("att-\(number)".utf8))
        return PromptAttachment(number: number, id: id, info: info ? AttachmentInfo(
            id: id, name: "file\(number).\(kind == .image ? "png" : "txt")", kind: kind,
            mimeType: kind == .image ? "image/png" : "text/plain", size: 1200) : nil)
    }

    static func bubbles(_ row: RowLayout, expanded: Bool? = nil) -> [CGRect] {
        row.pieces.filter { expanded == nil || (expanded! ? !$0.collapsedOnly : !$0.expandedOnly) }.flatMap { placed in
            placed.layout.decorations.compactMap { if case .bubble(let rect) = $0 { rect.offsetBy(dx: placed.origin.x, dy: placed.origin.y) } else { nil } }
        }
    }

    static func attachmentRows(_ row: RowLayout) -> [(RowLayout.PlacedPiece, AttachmentRowSlot)] {
        row.pieces.flatMap { placed in
            placed.layout.decorations.compactMap { if case .attachments(let slot) = $0 { (placed, slot) } else { nil } }
        }
    }

    // MARK: Long-press lift

    /// A queued prompt lifts its bubble alone: not the row, nor its caption.
    @Test func aPromptLiftsOnlyItsBubble() throws {
        let queued = PromptLayout.queued(QueuedPrompt(id: "q", text: "later", queuedAt: .distantPast), paused: false, rowID: "queued-q",
                                         version: 1, context: Self.context)
        let bubble = try #require(Self.bubbles(queued).first)
        let x = TranscriptRowPainter.contentX(width: 748)
        let lifts = TranscriptCellPlacement.lift(queued, expansion: [:], width: 748)
        #expect(lifts == [.init(rect: bubble.offsetBy(dx: x, dy: 0), radius: Metrics.cornerRadius)])
    }

    /// A row without a bubble lifts its content with a margin, never the row's spacing.
    @Test func aReplyLiftsItsContentWithoutTheActionStrip() throws {
        var context = Self.context
        context.nested = true
        let row = try Self.layout(Self.prompt("plain"), context: context)
        let lift = try #require(TranscriptCellPlacement.lift(row, expansion: [:], width: 748).first)
        let margin = Double(Spacing.s)
        #expect(near(lift.rect.minY, -margin))
        #expect(near(lift.rect.maxY, row.height + margin))
    }

    // MARK: Bubble

    /// A short prompt's bubble hugs its text against the trailing edge, the text inside its padding, from y = 0.
    @Test func aShortPromptsBubbleHugsItsTextAtTheTrailingEdge() throws {
        let row = try Self.layout(Self.prompt("hi there"))
        let bubble = try #require(Self.bubbles(row).first)
        let text = try #require(row.pieces.first?.layout.texts.first)
        #expect(abs(bubble.maxX - 700) < 0.5)
        #expect(near(bubble.minY, 0))
        let ink = PromptLayout.inkWidth(text.layout)
        #expect(abs(bubble.width - (ink + 2 * Metrics.horizontalPadding)) < 0.5)
        #expect(near(bubble.height, text.layout.height + 2 * Metrics.verticalPadding))
        #expect(text.origin == CGPoint(x: Metrics.horizontalPadding, y: Metrics.verticalPadding))
        #expect(near(row.height, bubble.maxY))
        #expect(row.collapsedHeight == nil && row.toggle == nil)
        #expect(text.layout.string.string == "hi there")
    }

    /// A long line wraps at the widest bubble: `widthFraction` of the row, padding inside it.
    @Test func aLongPromptWrapsAtTheBubblesWidestWidth() throws {
        let row = try Self.layout(Self.prompt(String(repeating: "word ", count: 80)))
        let bubble = try #require(Self.bubbles(row).first)
        let text = try #require(row.pieces.first?.layout.texts.first)
        #expect(text.layout.lines.count > 1)
        #expect(bubble.width <= 700 * Metrics.widthFraction + 0.5)
        #expect(text.layout.lines.allSatisfy { $0.width - CTLineGetTrailingWhitespaceWidth($0.line) <= 700 * Metrics.widthFraction - 2 * Metrics.horizontalPadding + 0.5 })
    }

    /// The bubble is one element named `prompt-bubble-<id>` reading the raw prompt (tokens as typed).
    @Test func theBubbleContainsItsDrawnText() throws {
        let row = try Self.layout(Self.prompt("see [Image #1] and [Image #7]", attachments: [Self.attachment(1)]))
        let region = try #require(row.regions.first)
        #expect(region.id == "prompt-bubble-p")
        #expect(region.kind == .container, "a container, as `PromptBlock`'s bubble: its text a child")
        #expect(region.text == "see Image #1 and [Image #7]", "the text as drawn: a token's chip, a stray token literal")
        #expect(region.rect == Self.bubbles(row).first)
    }

    // MARK: Clamp

    /// Text taller than the clamp lays out both states: collapsed = the clamp under a fade plus Show more, expanded = all
    /// of it plus Show less; the toggle moves with its label.
    @Test func aTallPromptIsClampedWithBothStatesLaidOut() throws {
        let row = try Self.layout(Self.prompt((1 ... 40).map { "line \($0)" }.joined(separator: "\n")))
        let collapsed = try #require(row.collapsedHeight)
        let text = try #require(row.pieces.first { $0.expandedOnly }?.layout.texts.first)
        let frame = Metrics.toggleHeight + 2 * Metrics.verticalPadding
        #expect(text.layout.height > Metrics.clampHeight)
        #expect(Self.bubbles(row, expanded: false).map(\.height).count == 1)
        #expect(near(Self.bubbles(row, expanded: false).first.map { Double($0.height) } ?? 0, Metrics.clampHeight + frame))
        #expect(near(Self.bubbles(row, expanded: true).first.map { Double($0.height) } ?? 0, text.layout.height + frame))
        #expect(near(collapsed, Metrics.clampHeight + frame))
        #expect(near(row.height, text.layout.height + frame))
        let clamped = try #require(row.pieces.first { $0.clipHeight != nil })
        #expect(clamped.collapsedOnly && clamped.clipHeight == Metrics.clampHeight)
        let fade = try #require(clamped.layout.decorations.first)
        #expect(fade == .fade(CGRect(x: 0, y: Metrics.clampHeight - Metrics.fadeHeight,
                                     width: 700 * Metrics.widthFraction - 2 * Metrics.horizontalPadding,
                                     height: Metrics.fadeHeight)))
        let more = try #require(row.toggle(expanded: false)), less = try #require(row.toggle(expanded: true))
        #expect(near(more.maxY, Metrics.verticalPadding + Metrics.clampHeight + Metrics.toggleHeight))
        #expect(near(less.maxY, Metrics.verticalPadding + text.layout.height + Metrics.toggleHeight))
        let toggle = try #require(row.regions.first { $0.kind == .toggle })
        #expect(toggle.id == "prompt-show-more-p")
        #expect(toggle.text(expanded: false) == "Show more" && toggle.text(expanded: true) == "Show less")
        #expect(toggle.rect(expanded: false) == more && toggle.rect(expanded: true) == less)
    }

    /// Text exactly under the clamp is not clamped.
    @Test func textUnderTheClampHasNoToggle() throws {
        let row = try Self.layout(Self.prompt((1 ... 5).map { "line \($0)" }.joined(separator: "\n")))
        #expect(row.collapsedHeight == nil && row.toggle == nil)
        #expect(row.regions.count == 1)
    }

    // MARK: Tokens

    /// Attachment tokens draw as `Image #n` runs in the accent role with a wash; an unmatched token stays as typed.
    @Test func attachmentTokensAreChipRuns() throws {
        let row = try Self.layout(Self.prompt("see [Image #1] and [File #2] not [Image #9]",
                                              attachments: [Self.attachment(1), Self.attachment(2, kind: .file)]))
        let text = try #require(row.pieces.first?.layout.texts.first?.layout)
        #expect(text.string.string == "see Image #1 and File #2 not [Image #9]")
        #expect(text.tokens.count == 2)
        let runs = text.lines.flatMap(\.runs).filter { $0.role == .link }
        #expect(runs.map { (text.string.string as NSString).substring(with: $0.range) } == ["Image #1", "File #2"])
    }

    /// Touching tokens keep a hair space between them (`PromptTokenRuns.segments`), shared with the SwiftUI bubble.
    @Test func touchingTokensKeepAHairSpace() {
        let segments = PromptTokenRuns.segments(text: "[Image #1][Image #2]",
                                                attachments: [Self.attachment(1), Self.attachment(2)])
        #expect(segments == [.token("Image #1"), .text("\u{200A}"), .token("Image #2")])
        #expect(PromptTokenRuns.segments(text: "plain", attachments: [Self.attachment(1)]) == nil)
        #expect(PromptTokenRuns.segments(text: "[Image #1]", attachments: nil) == nil)
    }

    // MARK: Attachments

    /// Tiles sit under the bubble, `attachmentRowSpacing` below it, against the trailing edge: images square, files
    /// chip-wide, `Spacing.s` apart; no-info entries dropped.
    @Test func attachmentTilesSitUnderTheBubbleAtTheTrailingEdge() throws {
        let row = try Self.layout(Self.prompt("files", attachments: [Self.attachment(1), Self.attachment(2, kind: .file),
                                                                      Self.attachment(3, info: false)]))
        let bubble = try #require(Self.bubbles(row).first)
        let (placed, slot) = try #require(Self.attachmentRows(row).first)
        let side = Metrics.attachmentRowHeight
        #expect(near(placed.origin.y, bubble.maxY + Metrics.attachmentRowSpacing))
        #expect(slot.tiles.map(\.attachment.number) == [1, 2])
        #expect(slot.tiles.map(\.rect) == [CGRect(x: 0, y: 0, width: side, height: side),
                                           CGRect(x: side + Double(Spacing.s), y: 0, width: Double(AttachmentTile.fileChipWidth), height: side)])
        #expect(slot.rect.maxX == 700 && slot.rect.width == slot.contentWidth && !slot.scrolls)
        #expect(slot.rowID == "p")
        #expect(near(row.height, placed.origin.y + side))
    }

    /// More tiles than fit: the row is the bubble's widest and scrolls from the first.
    @Test func tooManyTilesScroll() throws {
        let row = try Self.layout(Self.prompt("", attachments: (1 ... 6).map { Self.attachment($0, kind: .file) }))
        let (placed, slot) = try #require(Self.attachmentRows(row).first)
        #expect(Self.bubbles(row).isEmpty, "no text, no bubble")
        #expect(Double(placed.origin.y) == 0, "no bubble, no spacing")
        #expect(slot.scrolls)
        #expect(abs(slot.rect.width - 700 * Metrics.widthFraction) < 0.5 && slot.rect.maxX == 700)
    }

    /// A clamped prompt's tiles follow its bubble in each state.
    @Test func aClampedPromptsTilesFollowEachState() throws {
        let row = try Self.layout(Self.prompt((1 ... 40).map { "line \($0)" }.joined(separator: "\n"),
                                              attachments: [Self.attachment(1)]))
        let rows = Self.attachmentRows(row)
        try #require(rows.count == 2)
        let expanded = try #require(rows.first { $0.0.expandedOnly }), collapsed = try #require(rows.first { $0.0.collapsedOnly })
        let expandedBubble = try #require(Self.bubbles(row, expanded: true).first)
        let collapsedBubble = try #require(Self.bubbles(row, expanded: false).first)
        #expect(near(expanded.0.origin.y, expandedBubble.maxY + Metrics.attachmentRowSpacing))
        #expect(near(collapsed.0.origin.y, collapsedBubble.maxY + Metrics.attachmentRowSpacing))
    }

    // MARK: Queued

    /// A queued prompt is its block dimmed, its caption (secondary) under the trailing edge, `Spacing.xs` below.
    @Test func aQueuedPromptIsDimmedWithItsCaption() throws {
        let queued = QueuedPrompt(id: "q1", text: "later", queuedAt: Date(timeIntervalSince1970: 0))
        let row = try Self.layout(.queued(queued, paused: true))
        #expect(row.id == "queued-q1")
        let bubble = try #require(Self.bubbles(row).first)
        let blocks = row.pieces.filter { !$0.layout.decorations.isEmpty }
        #expect(blocks.allSatisfy { $0.opacity == QueuedPromptView.opacity })
        let caption = try #require(row.pieces.last)
        #expect(caption.opacity == 1)
        #expect(caption.layout.texts.first?.layout.string.string == QueuedPromptView.caption(paused: true))
        #expect(near(caption.origin.y, bubble.maxY + PromptLayout.captionSpacing))
        #expect(abs(Double(caption.origin.x) + (caption.layout.texts.first?.layout.lines.first?.width ?? 0) - 700) < 0.5)
        #expect(row.regions.map(\.id) == ["prompt-bubble-q1", "queued-caption-queued-q1"])
        #expect(near(row.height, caption.origin.y + caption.layout.height))
    }

    /// Unpaused, the caption says Queued; paused or not is part of the row's version.
    @Test func theCaptionFollowsTheHold() throws {
        let queued = QueuedPrompt(id: "q1", text: "later", queuedAt: Date(timeIntervalSince1970: 0))
        let row = try Self.layout(.queued(queued, paused: false))
        #expect(row.regions.last?.text == QueuedPromptView.caption(paused: false))
        #expect(TranscriptItem.row(.queued(queued, paused: false)).contentVersion
            != TranscriptItem.row(.queued(queued, paused: true)).contentVersion)
    }

    /// #1512: one the running turn has says so, whether or not the queue is held.
    @Test func aDeliveredPromptSaysSo() throws {
        var queued = QueuedPrompt(id: "q1", text: "later", queuedAt: Date(timeIntervalSince1970: 0))
        let before = TranscriptItem.row(.queued(queued, paused: false)).contentVersion
        queued.delivered = true
        let row = try Self.layout(.queued(queued, paused: true))
        #expect(row.regions.last?.text == QueuedPromptView.caption(paused: false, delivered: true))
        #expect(row.regions.last?.text != QueuedPromptView.caption(paused: false))
        #expect(TranscriptItem.row(.queued(queued, paused: false)).contentVersion != before)
    }

    /// #1512: a quick reply is an agent's text across the row, secondary, under its label.
    @Test func aQuickReplyIsSecondaryTextUnderItsLabel() throws {
        let row = try Self.layout(.quickReply(id: "quick-reply-m", text: "Nearly **there**."))
        #expect(Self.bubbles(row).isEmpty)
        #expect(row.regions.first?.text == QuickReplyView.label)
        let texts = row.pieces.flatMap(\.layout.texts)
        #expect(texts.map(\.layout.string.string) == [QuickReplyView.label, "Nearly there."])
        #expect(texts.flatMap(\.layout.lines).flatMap(\.runs).allSatisfy { $0.role == .secondary })
        let body = try #require(row.pieces.last)
        #expect(near(body.origin.x, 0))
        #expect(body.origin.y > row.pieces[0].layout.height)
        #expect(!row.fadesIn)
        #expect(try Self.layout(.quickReply(id: "queued-quick-reply-m", text: "a")).fadesIn)
        #expect(TranscriptItem.row(.quickReply(id: "q", text: "a")).contentVersion != TranscriptItem.row(.quickReply(id: "q", text: "b")).contentVersion)
    }

    // MARK: Subagent

    /// A subagent's task prompt is secondary text across the row, no bubble.
    @Test func aSubagentPromptIsPlainText() throws {
        var context = Self.context
        context.nested = true
        let row = try Self.layout(Self.prompt("do the thing"), context: context)
        #expect(Self.bubbles(row).isEmpty)
        let text = try #require(row.pieces.first?.layout.texts.first)
        #expect(text.layout.lines.flatMap(\.runs).allSatisfy { $0.role == .secondary })
        #expect(row.regions.map(\.id) == ["subagent-prompt-p"])
        #expect(near(row.height, text.layout.height))
    }

    /// #1279: a subagent's task prompt is Markdown (an agent wrote it): its paragraphs and list items are prose rows, in
    /// the secondary style, its markers drawn; the first region names the prompt.
    @Test func aSubagentPromptRendersMarkdown() throws {
        var context = Self.context
        context.nested = true
        let row = try Self.layout(Self.prompt("Find **every** caller:\n\n- in Core\n- in UI"), context: context)
        #expect(Self.bubbles(row).isEmpty)
        let texts = row.pieces.flatMap(\.layout.texts)
        #expect(texts.filter { $0.role == .body }.count == 3)
        #expect(texts.contains { $0.role == .marker })
        #expect(texts.filter { $0.role == .body }.flatMap(\.layout.lines).flatMap(\.runs).allSatisfy { $0.role == .secondary })
        #expect(texts.map(\.layout.string.string).contains("Find every caller:"))
        #expect(row.regions.first?.id == "subagent-prompt-p")
        #expect(!row.sweepsIn)
    }

    /// #1279: the task detail shows a subagent's prompt as its transcript's first row, outside any subagent block: a
    /// prompt with a parent call is the subagent's, never a bubble.
    @Test func aTopLevelPromptWithAParentCallIsTheSubagents() throws {
        let row = try Self.layout(.prompt(UserMessage(id: "p", text: "do the thing", parentToolUseID: "call")))
        #expect(Self.bubbles(row).isEmpty)
        #expect(row.regions.map(\.id) == ["subagent-prompt-p"])
        // The same text without a parent is the person's own prompt: a bubble.
        #expect(!Self.bubbles(try Self.layout(Self.prompt("do the thing"))).isEmpty)
    }
}

/// #1338: no vertical insets.
extension PromptRowLayoutTests {
    @Test func promptsStartAtZeroAndEndAtTheirContent() throws {
        let sent = try Self.layout(Self.prompt("hi there"))
        let bubble = try #require(Self.bubbles(sent).first)
        #expect(bubble.minY == 0 && near(sent.height, bubble.maxY))

        let sending = try Self.layout(.sending(UserMessage(id: "s", text: "hi", parentToolUseID: nil, attachments: nil)))
        let dimmed = try #require(Self.bubbles(sending).first)
        #expect(dimmed.minY == 0 && near(sending.height, dimmed.maxY))

        var nested = Self.context
        nested.nested = true
        let plain = try Self.layout(Self.prompt("do the thing"), context: nested)
        #expect(plain.pieces.first?.origin.y == 0 && plain.regions.first?.rect.minY == 0)

        let tall = try Self.layout(Self.prompt((1 ... 40).map { "line \($0)" }.joined(separator: "\n")))
        let collapsedBubble = try #require(Self.bubbles(tall, expanded: false).first)
        #expect(near(try #require(tall.collapsedHeight), collapsedBubble.maxY))
    }
}
