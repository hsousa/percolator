import CoreGraphics
import CoreText
import Foundation
import PercolatorProtocol

/// A person's prompt as a row (ADR 0014, `PromptBlock`): a bubble against the trailing edge, at most
/// `PromptBubbleMetrics.widthFraction` of the row wide and hugging shorter text, its attachment tokens as chip runs
/// (`PromptTokenRuns`), its attachment tiles under it outside the clamp. Text taller than `clampHeight` is clamped under a
/// fade with Show more; both states are laid out (`collapsedHeight`), so the toggle lays nothing out. A queued prompt is
/// the same block dimmed with its caption under the trailing edge, one being sent the block dimmed alone; a subagent's task prompt plain secondary text.
enum PromptLayout {
    /// What separates the queued block from its caption (`QueuedPromptView`).
    static let captionSpacing = Double(Spacing.xs)

    /// A queued prompt's look (`QueuedPromptView`): the hold it is in.
    struct Queued: Sendable {
        let rowID: String
        let paused: Bool
    }

    static func make(id: String, message: UserMessage, queued: Queued? = nil, sending: Bool = false, version: Int,
                     context: TranscriptLayoutContext) -> RowLayout {
        if context.nested, queued == nil { return subagent(id: id, message: message, version: version, context: context) }
        let inset = TranscriptRowInsets.standard
        var block = Block.make(message: message, context: context, top: inset)
        var regions = block.regions
        var height = block.bottom(expanded: true), collapsedHeight = block.bottom(expanded: false)
        if sending { block.dim(QueuedPromptView.opacity) }
        if let queued {
            block.dim(QueuedPromptView.opacity)
            let caption = QueuedPromptView.caption(paused: queued.paused)
            let font = TranscriptFonts.system(size: TranscriptType.size(.caption, bodySize: context.bodySize))
            let text = TextLayout(TranscriptText.plain(caption, font: font, role: .secondary), x: 0,
                                  width: .greatestFiniteMagnitude, lineSpacing: 0)
            let width = text.lines.first?.width ?? 0
            let piece = PieceLayout(texts: [.init(layout: text, origin: .zero, role: .body)], quoteBar: nil, height: text.height)
            let x = context.width - width
            // Under the block in either state: placed once per state when the block's height differs.
            for expanded in block.isClamped ? [true, false] : [true] {
                let y = block.bottom(expanded: expanded) + captionSpacing
                block.pieces.append(.init(layout: piece, origin: CGPoint(x: x, y: y), quoteBarAbove: 0,
                                          expandedOnly: block.isClamped && expanded,
                                          collapsedOnly: block.isClamped && !expanded))
            }
            let rect = CGRect(x: x, y: height + captionSpacing, width: width, height: text.height)
            regions.append(AccessibleRegion(
                id: "queued-caption-\(queued.rowID)", rect: rect,
                collapsedRect: rect.offsetBy(dx: 0, dy: collapsedHeight - height), text: caption))
            height += captionSpacing + text.height
            collapsedHeight += captionSpacing + text.height
        }
        let strip = context.actionStrip
        var row = RowLayout(
            id: id, version: version, context: context, pieces: block.pieces, height: height + inset + strip,
            collapsedHeight: block.isClamped ? collapsedHeight + inset + strip : nil,
            toggle: block.toggle, collapsedToggle: block.collapsedToggle, regions: regions)
        row.fadesIn = queued != nil
        row.springsIn = queued == nil
        row.expansionKey = message.id == id ? nil : message.id
        return row
    }

    /// A queued prompt's row (`TranscriptRow.queued`): the bubble dimmed, its caption; its actions are the table's strip.
    static func queued(_ prompt: QueuedPrompt, paused: Bool, rowID: String, version: Int,
                       context: TranscriptLayoutContext) -> RowLayout {
        make(id: rowID,
             message: UserMessage(id: prompt.id, text: prompt.text.trimmingBlankLines, parentToolUseID: nil, attachments: prompt.attachments),
             queued: .init(rowID: rowID, paused: paused), version: version, context: context)
    }

    /// The bubble and the attachment row, both states, from `top`.
    private struct Block {
        var pieces: [RowLayout.PlacedPiece] = []
        var regions: [AccessibleRegion] = []
        var isClamped = false
        var toggle: CGRect?
        var collapsedToggle: CGRect?
        private var expandedBottom = 0.0
        private var collapsedBottom = 0.0

        func bottom(expanded: Bool) -> Double { expanded ? expandedBottom : collapsedBottom }

        mutating func dim(_ opacity: Double) {
            pieces = pieces.map { piece in
                var piece = piece
                piece.opacity = opacity
                return piece
            }
        }

        static func make(message: UserMessage, context: TranscriptLayoutContext, top: Double) -> Block {
            typealias Metrics = PromptBubbleMetrics
            var block = Block()
            var y = (expanded: top, collapsed: top)
            let maxWidth = context.width * Metrics.widthFraction
            if !message.text.isEmpty {
                let fonts = TranscriptFontsCache.fonts(bodySize: context.bodySize)
                let textWidth = max(maxWidth - 2 * Metrics.horizontalPadding, 1)
                let text = TextLayout(PromptLayout.text(message, fonts: fonts), x: 0, width: textWidth,
                                      lineSpacing: TranscriptType.lineSpacing(bodySize: context.bodySize))
                let clamped = text.height > Metrics.clampHeight
                let labelFont = TranscriptFonts.system(size: TranscriptType.size(.callout, bodySize: context.bodySize))
                let label = { (string: String) in
                    TextLayout(TranscriptText.plain(string, font: labelFont, role: .secondary), x: 0,
                               width: .greatestFiniteMagnitude, lineSpacing: 0)
                }
                let more = label(String(localized: "Show more", bundle: .module))
                let less = label(String(localized: "Show less", bundle: .module))
                var contentWidth = PromptLayout.inkWidth(text)
                if clamped { contentWidth = max(contentWidth, PromptLayout.inkWidth(more), PromptLayout.inkWidth(less)) }
                let bubbleWidth = min(contentWidth, textWidth) + 2 * Metrics.horizontalPadding
                let bubbleX = context.width - bubbleWidth
                let textOrigin = CGPoint(x: Metrics.horizontalPadding, y: Metrics.verticalPadding)
                let id = "prompt-bubble-\(message.id)"
                if !clamped {
                    let height = text.height + 2 * Metrics.verticalPadding
                    let bubble = CGRect(x: 0, y: 0, width: bubbleWidth, height: height)
                    let piece = PieceLayout(texts: [.init(layout: text, origin: textOrigin, role: .body)], quoteBar: nil,
                                            height: height, decorations: [.bubble(bubble)])
                    block.pieces.append(.init(layout: piece, origin: CGPoint(x: bubbleX, y: top), quoteBarAbove: 0))
                    block.regions.append(AccessibleRegion(id: id, rect: bubble.offsetBy(dx: bubbleX, dy: top),
                                                          text: text.string.string, kind: .container))
                    y = (top + height, top + height)
                } else {
                    block.isClamped = true
                    // Expanded: all of the text, Show less under it. Collapsed: the top `clampHeight` under a fade, Show more.
                    for expanded in [true, false] {
                        let shown = expanded ? text.height : Metrics.clampHeight
                        let height = shown + Metrics.toggleHeight + 2 * Metrics.verticalPadding
                        let bubble = CGRect(x: 0, y: 0, width: bubbleWidth, height: height)
                        let toggleLabel = expanded ? less : more
                        // The label sits at the bottom of the toggle's band (`frame(height:alignment: .bottom)`).
                        let labelOrigin = CGPoint(x: Metrics.horizontalPadding,
                                                  y: Metrics.verticalPadding + shown + Metrics.toggleHeight - toggleLabel.height)
                        var texts: [PieceLayout.PlacedText] = [.init(layout: toggleLabel, origin: labelOrigin, role: .chrome)]
                        if expanded { texts.insert(.init(layout: text, origin: textOrigin, role: .body), at: 0) }
                        let frame = PieceLayout(texts: texts, quoteBar: nil, height: height, decorations: [.bubble(bubble)])
                        block.pieces.append(.init(layout: frame, origin: CGPoint(x: bubbleX, y: top), quoteBarAbove: 0,
                                                  expandedOnly: expanded, collapsedOnly: !expanded))
                        if !expanded {
                            let fade = CGRect(x: 0, y: Metrics.clampHeight - Metrics.fadeHeight, width: textWidth,
                                              height: Metrics.fadeHeight)
                            let clampedText = PieceLayout(texts: [.init(layout: text, origin: .zero, role: .body)],
                                                          quoteBar: nil, height: Metrics.clampHeight, decorations: [.fade(fade)])
                            block.pieces.append(.init(
                                layout: clampedText, origin: CGPoint(x: bubbleX + textOrigin.x, y: top + textOrigin.y),
                                quoteBarAbove: 0, collapsedOnly: true, clipHeight: Metrics.clampHeight))
                        }
                        let toggle = CGRect(x: bubbleX + labelOrigin.x, y: top + labelOrigin.y,
                                            width: toggleLabel.lines.first?.width ?? 0, height: toggleLabel.height)
                        if expanded {
                            block.toggle = toggle
                            y.expanded = top + height
                        } else {
                            block.collapsedToggle = toggle
                            y.collapsed = top + height
                        }
                    }
                    let expandedBubble = CGRect(x: bubbleX, y: top, width: bubbleWidth, height: y.expanded - top)
                    let collapsedBubble = CGRect(x: bubbleX, y: top, width: bubbleWidth, height: y.collapsed - top)
                    block.regions.append(AccessibleRegion(id: id, rect: expandedBubble, collapsedRect: collapsedBubble,
                                                          text: text.string.string, kind: .container))
                    if let toggle = block.toggle, let collapsed = block.collapsedToggle {
                        block.regions.append(AccessibleRegion(
                            id: "prompt-show-more-\(message.id)", rect: toggle, collapsedRect: collapsed,
                            text: less.string.string, kind: .toggle, collapsedText: more.string.string))
                    }
                }
            }
            let items = PromptAttachmentRow.items(message.attachments)
            if !items.isEmpty {
                let hasBubble = !message.text.isEmpty
                let gap = hasBubble ? Metrics.attachmentRowSpacing : 0
                let slot = attachmentRow(items, rowID: message.id, maxWidth: maxWidth, width: context.width)
                let piece = PieceLayout(texts: [], quoteBar: nil, height: slot.rect.height,
                                        decorations: [.attachments(slot)])
                for expanded in block.isClamped ? [true, false] : [true] {
                    let rowY = (expanded ? y.expanded : y.collapsed) + gap
                    block.pieces.append(.init(layout: piece, origin: CGPoint(x: 0, y: rowY), quoteBarAbove: 0,
                                              expandedOnly: block.isClamped && expanded,
                                              collapsedOnly: block.isClamped && !expanded))
                }
                y = (y.expanded + gap + slot.rect.height, y.collapsed + gap + slot.rect.height)
            }
            block.expandedBottom = y.expanded
            block.collapsedBottom = y.collapsed
            return block
        }

        /// The tiles in one 56 pt row (`PromptAttachmentRow`): images square, files `AttachmentTile.fileChipWidth`,
        /// `Spacing.s` apart; against the trailing edge while they fit `maxWidth`, else the row is `maxWidth` wide and
        /// scrolls from the first. Rects piece-relative (the row) and content-relative (the tiles).
        static func attachmentRow(_ items: [PromptAttachment], rowID: String, maxWidth: Double,
                                  width: Double) -> AttachmentRowSlot {
            let side = PromptBubbleMetrics.attachmentRowHeight
            var x = 0.0
            var tiles: [AttachmentRowSlot.Tile] = []
            for item in items {
                if !tiles.isEmpty { x += Double(Spacing.s) }
                let tileWidth = item.info?.kind == .file ? Double(AttachmentTile.fileChipWidth) : side
                tiles.append(.init(attachment: item, rect: CGRect(x: x, y: 0, width: tileWidth, height: side)))
                x += tileWidth
            }
            let rowWidth = min(x, maxWidth)
            return AttachmentRowSlot(rect: CGRect(x: width - rowWidth, y: 0, width: rowWidth, height: side),
                                     contentWidth: x, tiles: tiles, rowID: rowID)
        }
    }

    /// A subagent's task prompt (`SubagentPrompt`): plain secondary prose across the row.
    private static func subagent(id: String, message: UserMessage, version: Int, context: TranscriptLayoutContext) -> RowLayout {
        let inset = TranscriptRowInsets.standard
        let fonts = TranscriptFontsCache.fonts(bodySize: context.bodySize)
        let text = TextLayout(TranscriptText.plain(message.text, font: fonts.body, role: .secondary), x: 0, width: context.width,
                              lineSpacing: TranscriptType.lineSpacing(bodySize: context.bodySize))
        let piece = PieceLayout(texts: [.init(layout: text, origin: .zero, role: .body)], quoteBar: nil, height: text.height)
        return RowLayout(
            id: id, version: version, context: context,
            pieces: [.init(layout: piece, origin: CGPoint(x: 0, y: inset), quoteBarAbove: 0)],
            height: inset + text.height + inset + context.actionStrip,
            regions: [AccessibleRegion(id: "subagent-prompt-\(message.id)",
                                       rect: CGRect(x: 0, y: inset, width: context.width, height: text.height),
                                       text: message.text)])
    }

    /// The bubble's text: body prose, tokens as medium-weight accent runs on a wash (`PromptTokenRuns`).
    static func text(_ message: UserMessage, fonts: TranscriptFonts) -> NSAttributedString {
        guard let segments = PromptTokenRuns.segments(text: message.text, attachments: message.attachments) else {
            return TranscriptText.plain(message.text, font: fonts.body)
        }
        let medium = TranscriptFonts.weighted(size: fonts.bodySize, weight: 0.23)
        let out = NSMutableAttributedString()
        for segment in segments {
            switch segment {
            case .text(let plain): out.append(TranscriptText.plain(plain, font: fonts.body))
            case .token(let label):
                let chip = NSMutableAttributedString(attributedString: TranscriptText.plain(label, font: medium, role: .link))
                chip.addAttribute(.transcriptToken, value: true, range: NSRange(location: 0, length: chip.length))
                out.append(chip)
            }
        }
        return out
    }

    /// The widest line's ink, trailing whitespace left out (what a hugging bubble wraps).
    static func inkWidth(_ text: TextLayout) -> Double {
        text.lines.map { $0.width - CTLineGetTrailingWhitespaceWidth($0.line) }.max() ?? 0
    }
}
