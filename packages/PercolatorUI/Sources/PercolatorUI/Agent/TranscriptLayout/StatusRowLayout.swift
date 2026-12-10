import CoreGraphics
import CoreText
import Foundation
import PercolatorProtocol

/// The transcript's one-line status rows as layouts (ADR 0014): a turn's footer (`TurnFooter`), an exit (`ExitRow`), a
/// provider notice (`AgentNoticeRow`) and the live activity line (`TurnActivityRow`). A glyph is a tinted symbol slot;
/// Retry, the bubbles and the ticking word and time are the cell's own, in slots laid out here.
enum StatusRowLayout {
    /// A symbol's slot is this many times its point size wide (SF Symbols run about 1.1-1.25 times).
    static let symbolWidthRatio = 1.25
    /// Room for Retry (a regular push button) beside an exit: its title's width plus the bezel's.
    static let retryBezelWidth = 24.0
    static let retryHeight = 22.0
    /// The activity time's widest common text (`TurnActivityRules.elapsed`), reserved so the words truncate before it.
    static let elapsedSample = "00m 00s"

    // MARK: Icon

    /// A row's icon, unframed, centred in the icon column on a line `midY` down: every row with an icon uses it, so
    /// icons and text line up down the transcript (text at `tileTextX`). Work reads in `.secondary`; a status in a
    /// solid circle of its colour.
    static func icon(_ symbol: String, tint: SymbolSlot.Tint = .secondary, midY: Double,
                     context: TranscriptLayoutContext) -> PieceLayout.Decoration {
        let rect = CGRect(x: 0, y: midY - ToolLine.tileSize / 2, width: ToolLine.tileSize, height: ToolLine.tileSize)
        return .symbol(SymbolSlot(name: symbol, rect: rect, tint: tint,
                                  pointSize: TranscriptType.size(.body, bodySize: context.bodySize)))
    }

    static var tileTextX: Double { ToolLine.tileSize + Double(Spacing.m) }

    // MARK: Turn footer

    /// The line that ends a turn. A finished one is quiet: `TurnFooterText`, metadata, secondary, monospaced digits.
    /// One with a mark (interrupted, failed) is an event: the mark's icon, then the words at body size.
    static func turn(id: String, result: TurnResult, at: Date? = nil, version: Int, context: TranscriptLayoutContext) -> RowLayout {
        let string = TurnFooterText.text(for: result, showsCost: context.showsCost, at: at)
        guard let mark = TurnFooterText.mark(for: result) else {
            let size = TranscriptType.size(.metadata, bodySize: context.bodySize)
            let font = TranscriptFonts.monospacedDigits(TranscriptFonts.system(size: size))
            return line(id: id, version: version, context: context, symbol: nil,
                        text: TranscriptText.plain(string, font: font, role: .secondary), region: (nil, string))
        }
        let font = TranscriptFonts.monospacedDigits(TranscriptFonts.system(size: context.bodySize))
        return line(id: id, version: version, context: context, symbol: (mark.symbol, mark.tint),
                    text: TranscriptText.plain(string, font: font, role: mark.isError ? .error : .secondary),
                    region: (nil, string))
    }

    // MARK: Notice

    /// A provider's informational line: its level's icon (secondary, waiting orange, error red), then the text, body
    /// size secondary, wrapped beside it.
    static func notice(id: String, notice: AgentNotice, version: Int, context: TranscriptLayoutContext) -> RowLayout {
        let tint: SymbolSlot.Tint = switch notice.level {
        case .info: .secondary
        case .warning: .waiting
        case .error: .error
        }
        let font = TranscriptFonts.system(size: context.bodySize)
        return line(id: id, version: version, context: context, symbol: (AgentNoticeStyle.symbol(for: notice.level), tint),
                    text: TranscriptText.plain(notice.text, font: font, role: .secondary),
                    region: ("agent-notice", AgentNoticeStyle.accessibilityLabel(for: notice)))
    }

    /// Wrapped text, behind an icon centred on its first line when it has a symbol.
    private static func line(id: String, version: Int, context: TranscriptLayoutContext, symbol: (String, SymbolSlot.Tint)?,
                             text string: NSAttributedString, region: (id: String?, label: String)) -> RowLayout {
        let x = symbol == nil ? 0 : tileTextX
        let text = TextLayout(string, x: 0, width: max(context.width - x, 1), lineSpacing: 0)
        let lineHeight = text.lines.first.map { $0.bottom - $0.top } ?? text.height
        let textY = symbol == nil ? 0 : max((ToolLine.tileSize - lineHeight) / 2, 0)
        var height = textY + text.height
        var decorations: [PieceLayout.Decoration] = []
        if let symbol {
            let midY = textY + lineHeight / 2
            decorations = [icon(symbol.0, tint: symbol.1, midY: midY, context: context)]
            height = max(height, midY + ToolLine.tileSize / 2)
        }
        let piece = PieceLayout(texts: [.init(layout: text, origin: CGPoint(x: x, y: textY), role: .body)], quoteBar: nil,
                                height: height, decorations: decorations)
        return RowLayout(id: id, version: version, context: context,
                         pieces: [.init(layout: piece, origin: CGPoint(x: 0, y: 0), quoteBarAbove: 0)],
                         height: height,
                         regions: [AccessibleRegion(id: region.id,
                                                    rect: CGRect(x: 0, y: 0, width: context.width, height: height),
                                                    text: region.label)])
    }

    // MARK: Exit

    /// What happened (body size) over the exit's message (caption monospaced, secondary, at most
    /// `ExitRowText.messageLineLimit` lines), behind an error icon; Retry's slot at the trailing edge, centred on the
    /// title's line. The slot is always reserved: whether the surface offers Retry isn't part of the layout.
    static func exit(id: String, title: String, message: String?, version: Int, context: TranscriptLayoutContext) -> RowLayout {
        let glyphSize = TranscriptType.size(.body, bodySize: context.bodySize)
        let titleFont = TranscriptFonts.system(size: context.bodySize)
        let retryTitle = TextLayout(TranscriptText.plain(String(localized: "Retry", bundle: .module),
                                                         font: TranscriptFonts.system(size: glyphSize)),
                                    x: 0, width: .greatestFiniteMagnitude, lineSpacing: 0)
        let retryWidth = (retryTitle.lines.first?.width ?? 0) + retryBezelWidth
        let textX = tileTextX
        let columnWidth = max(context.width - textX - 2 * Double(Spacing.m) - retryWidth, 1)
        let titleText = TextLayout(TranscriptText.plain(title, font: titleFont), x: 0, width: columnWidth, lineSpacing: 0)
        let titleLine = titleText.lines.first.map { $0.bottom - $0.top } ?? glyphSize
        // Retry and the tile, centred on the title's first line, may reach above it: the content moves down by that much.
        let shift = max((max(retryHeight, ToolLine.tileSize) - titleLine) / 2, 0)
        var texts: [PieceLayout.PlacedText] = [.init(layout: titleText, origin: CGPoint(x: textX, y: shift), role: .body)]
        var bottom = shift + titleText.height
        var label = title
        if let message, !message.isEmpty {
            let font = TranscriptFonts.monospaced(size: TranscriptType.size(.caption, bodySize: context.bodySize))
            let messageText = TextLayout(TranscriptText.plain(message, font: font, role: .secondary), x: 0, width: columnWidth,
                                         lineSpacing: 0, maxLines: ExitRowText.messageLineLimit)
            bottom += Double(Spacing.xs)
            texts.append(.init(layout: messageText, origin: CGPoint(x: textX, y: bottom), role: .body))
            bottom += messageText.height
            label += "\n" + message
        }
        let retry = CGRect(x: context.width - retryWidth, y: shift + titleLine / 2 - retryHeight / 2, width: retryWidth,
                           height: retryHeight)
        let height = max(bottom, retry.maxY)
        let glyph = icon("exclamationmark.circle.fill", tint: .error, midY: shift + titleLine / 2, context: context)
        let piece = PieceLayout(texts: texts, quoteBar: nil, height: height, decorations: [glyph, .retry(retry)])
        return RowLayout(id: id, version: version, context: context,
                         pieces: [.init(layout: piece, origin: CGPoint(x: 0, y: 0), quoteBarAbove: 0)],
                         height: height,
                         regions: [AccessibleRegion(id: nil, rect: CGRect(x: 0, y: 0, width: retry.minX, height: height),
                                                    text: label)])
    }

    // MARK: Activity

    /// The activity line's metrics, shared with the live slot (`ToolLayout.liveSlot`): as tall as a tool header, the
    /// bubbles centred in the tool rows' tile column, the text where their titles start.
    struct ActivityLine {
        let mark: Double
        let height: Double
        let baseline: Double

        var bubbles: CGRect {
            CGRect(x: (ToolLine.tileSize - mark) / 2, y: (height - mark) / 2, width: mark, height: mark)
        }

        var textX: Double { ToolLine.tileSize + Double(Spacing.m) }
    }

    static func activityLine(context: TranscriptLayoutContext) -> ActivityLine {
        let size = context.bodySize
        let mark = TurnActivityMetrics.markSize(bodySize: size)
        let probe = TextLayout(TranscriptText.plain(TurnActivityWords.all[0], font: TranscriptFonts.system(size: size)), x: 0,
                               width: .greatestFiniteMagnitude, lineSpacing: 0)
        let line = probe.lines.first
        let height = max(line.map { $0.bottom - $0.top } ?? size, ToolLine.tileSize)
        let baseline = (height - (line.map { $0.bottom - $0.top } ?? 0)) / 2 + (line.map { $0.origin.y - $0.top } ?? size)
        return ActivityLine(mark: mark, height: height, baseline: baseline)
    }

    /// The live line while the agent works (#654): the rising bubbles, then a word (body size, the brand colour) and,
    /// from `TurnActivityRules.elapsedThreshold` on, the turn's time where the live slot has it, both drawn by the cell
    /// each second in their slot (`ActivityWordsLine`), so the word changing lays nothing out.
    static func activity(_ activity: TurnActivity, version: Int, context: TranscriptLayoutContext) -> RowLayout {
        if activity.status == .compacting { return compacting(activity, version: version, context: context) }
        let size = context.bodySize
        let line = activityLine(context: context)
        let trailing = ToolLayout.Trailing(context: context, chevronSize: TranscriptType.size(.caption2, bodySize: size))
        let decorations: [PieceLayout.Decoration] = [
            .bubbles(line.bubbles),
            .activityWords(ActivityWordsSlot(x: line.textX, height: line.height, baseline: line.baseline, fontSize: size,
                                             timeEnd: trailing.left - line.textX,
                                             timeSize: TranscriptType.size(.metadata, bodySize: size),
                                             start: activity.startedAt)),
        ]
        let height = line.height
        let piece = PieceLayout(texts: [], quoteBar: nil, height: height, decorations: decorations)
        return RowLayout(id: TurnActivity.rowID, version: version, context: context,
                         pieces: [.init(layout: piece, origin: CGPoint(x: 0, y: 0), quoteBarAbove: 0)],
                         height: height,
                         regions: [AccessibleRegion(id: TurnActivity.rowID,
                                                    rect: CGRect(x: 0, y: 0, width: context.width, height: height),
                                                    text: TurnActivityRules.text(.working))])
    }

    // MARK: Compacting

    /// The compacting card (#910), in the activity row's place while the agent compacts: a bordered card (the task card's
    /// fill and border) with the title (callout), the indeterminate bar (no percentage: Claude gives none) and, under it,
    /// what happens (secondary) with the time from `TurnActivityRules.elapsedThreshold` on, drawn by the cell each second.
    private static func compacting(_ activity: TurnActivity, version: Int, context: TranscriptLayoutContext) -> RowLayout {
        let padding = Double(Spacing.m)
        let gap = Double(Spacing.s)
        let font = TranscriptFonts.system(size: context.bodySize)
        let words = TurnActivityRules.text(.compacting)
        let detailWords = String(localized: "Summarizing earlier messages", bundle: .module)
        let sample = TextLayout(TranscriptText.plain(elapsedSample, font: TranscriptFonts.monospacedDigits(font), role: .secondary),
                                x: 0, width: .greatestFiniteMagnitude, lineSpacing: 0)
        let elapsedReserve = activity.startedAt == nil ? 0 : gap + (sample.lines.first?.width ?? 0)
        // The card grows past its minimum so the detail and the time never truncate (the row's width still caps it).
        let natural = TextLayout(TranscriptText.plain(detailWords, font: font, role: .secondary), x: 0,
                                 width: .greatestFiniteMagnitude, lineSpacing: 0)
        let naturalTitle = TextLayout(TranscriptText.plain(words, font: font, role: .primary), x: 0,
                                      width: .greatestFiniteMagnitude, lineSpacing: 0)
        let needed = max(PromptLayout.inkWidth(natural) + elapsedReserve, PromptLayout.inkWidth(naturalTitle)) + 2 * padding
        let width = min(context.width, max(TodoCardLayout.minWidth, needed.rounded(.up)))
        let inner = max(width - 2 * padding, 1)
        let title = TextLayout(TranscriptText.plain(words, font: font, role: .primary), x: 0, width: inner, lineSpacing: 0,
                               maxLines: 1, truncation: .end)
        let detail = TextLayout(TranscriptText.plain(detailWords, font: font, role: .secondary), x: 0,
                                width: max(inner - elapsedReserve, 1), lineSpacing: 0, maxLines: 1, truncation: .end)
        let barHeight = TurnActivityMetrics.barHeight
        let titleY = padding
        let barY = titleY + title.height + gap
        let detailY = barY + barHeight + gap
        let bottom = detailY + detail.height + padding
        // The time follows the detail on its baseline (relative to the detail's piece).
        var detailDecorations: [PieceLayout.Decoration] = []
        if let start = activity.startedAt, let line = detail.lines.first {
            detailDecorations.append(.elapsed(ElapsedSlot(x: PromptLayout.inkWidth(detail) + gap, baseline: line.origin.y,
                                                          fontSize: context.bodySize, start: start)))
        }
        // One piece placed at the card's content origin: the title and detail text, the bar and the time over them.
        var build = ToolLayout.Build(top: 0)
        let titlePiece = PieceLayout(texts: [.init(layout: title, origin: .zero, role: .body)], quoteBar: nil, height: title.height)
        build.add(titlePiece, at: CGPoint(x: padding, y: titleY))
        let barPiece = PieceLayout(texts: [], quoteBar: nil, height: barHeight,
                                   decorations: [.indeterminateBar(CGRect(x: 0, y: 0, width: inner, height: barHeight))])
        build.add(barPiece, at: CGPoint(x: padding, y: barY))
        let detailPiece = PieceLayout(texts: [.init(layout: detail, origin: .zero, role: .body)], quoteBar: nil,
                                      height: detail.height, decorations: detailDecorations)
        build.add(detailPiece, at: CGPoint(x: padding, y: detailY))
        let box = CGRect(x: 0, y: 0, width: width, height: bottom)
        build.backdrops.append(.init(rect: box, radius: ToolLayout.cornerRadius, kind: .fill(.quaternaryHalf)))
        build.backdrops.append(.init(rect: box, radius: ToolLayout.cornerRadius, kind: .border(.quaternary)))
        build.regions.append(AccessibleRegion(id: TurnActivity.rowID, rect: box, text: words))
        return build.row(id: TurnActivity.rowID, version: version, context: context, height: bottom)
    }
}
