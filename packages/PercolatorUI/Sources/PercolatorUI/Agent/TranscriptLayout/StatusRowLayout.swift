import CoreGraphics
import CoreText
import Foundation
import PercolatorProtocol

/// The transcript's one-line status rows as layouts (ADR 0014): a turn's footer (`TurnFooter`), an exit (`ExitRow`), a
/// provider notice (`AgentNoticeRow`) and the live activity line (`TurnActivityRow`). A glyph is a tinted symbol slot;
/// Retry, the spinner and the ticking time are the cell's own views in slots laid out here.
enum StatusRowLayout {
    /// A symbol's slot is this many times its point size wide (SF Symbols run about 1.1-1.25 times).
    static let symbolWidthRatio = 1.25
    /// Room for Retry (a regular push button) beside an exit: its title's width plus the bezel's.
    static let retryBezelWidth = 24.0
    static let retryHeight = 22.0
    /// The activity time's widest common text (`TurnActivityRules.elapsed`), reserved so the words truncate before it.
    static let elapsedSample = "00m 00s"

    // MARK: Turn footer

    /// The quiet line that ends a turn: a clock (limit) or warning (failed) glyph, then `TurnFooterText` in the
    /// metadata style, secondary (error red when failed), monospaced digits.
    static func turn(id: String, result: TurnResult, limit: AgentLimit?, at: Date? = nil, version: Int,
                     context: TranscriptLayoutContext) -> RowLayout {
        let size = TranscriptType.size(.metadata, bodySize: context.bodySize)
        let font = TranscriptFonts.monospacedDigits(TranscriptFonts.system(size: size))
        let string = TurnFooterText.text(for: result, limit: limit, showsCost: context.showsCost, at: at)
        let symbol: (String, SymbolSlot.Tint)? = limit != nil ? ("clock.fill", .waiting)
            : result.isError ? ("exclamationmark.triangle.fill", .error) : nil
        let role: TextRole = limit == nil && result.isError ? .error : .secondary
        return line(id: id, version: version, context: context, symbol: symbol, symbolSize: size, spacing: Double(Spacing.s),
                    text: TranscriptText.plain(string, font: font, role: role), region: (nil, string))
    }

    // MARK: Notice

    /// A provider's informational line: its level's glyph (secondary, waiting orange, error red), then the text,
    /// callout secondary, wrapped beside it.
    static func notice(id: String, notice: AgentNotice, version: Int, context: TranscriptLayoutContext) -> RowLayout {
        let size = TranscriptType.size(.callout, bodySize: context.bodySize)
        let tint: SymbolSlot.Tint = switch notice.level {
        case .info: .secondary
        case .warning: .waiting
        case .error: .error
        }
        return line(id: id, version: version, context: context, symbol: (AgentNoticeStyle.symbol(for: notice.level), tint),
                    symbolSize: size, spacing: Double(Spacing.s),
                    text: TranscriptText.plain(notice.text, font: TranscriptFonts.system(size: size), role: .secondary),
                    region: ("agent-notice", AgentNoticeStyle.accessibilityLabel(for: notice)))
    }

    /// A glyph beside wrapped text on its first line, between the row's insets.
    private static func line(id: String, version: Int, context: TranscriptLayoutContext, symbol: (String, SymbolSlot.Tint)?,
                             symbolSize: Double, spacing: Double, text string: NSAttributedString,
                             region: (id: String?, label: String)) -> RowLayout {
        let inset = TranscriptRowInsets.standard
        var x = 0.0
        var decorations: [PieceLayout.Decoration] = []
        let probe = TextLayout(string, x: 0, width: .greatestFiniteMagnitude, lineSpacing: 0)
        let lineHeight = probe.lines.first.map { $0.bottom - $0.top } ?? symbolSize
        if let symbol {
            let width = symbolSize * symbolWidthRatio
            decorations.append(.symbol(SymbolSlot(name: symbol.0, rect: CGRect(x: 0, y: 0, width: width, height: lineHeight),
                                                  tint: symbol.1)))
            x = width + spacing
        }
        let text = TextLayout(string, x: 0, width: max(context.width - x, 1), lineSpacing: 0)
        let height = max(text.height, lineHeight)
        let piece = PieceLayout(texts: [.init(layout: text, origin: CGPoint(x: x, y: 0), role: .body)], quoteBar: nil,
                                height: height, decorations: decorations)
        return RowLayout(id: id, version: version, context: context,
                         pieces: [.init(layout: piece, origin: CGPoint(x: 0, y: inset), quoteBarAbove: 0)],
                         height: inset + height + inset,
                         regions: [AccessibleRegion(id: region.id,
                                                    rect: CGRect(x: 0, y: inset, width: context.width, height: height),
                                                    text: region.label)])
    }

    // MARK: Exit

    /// What happened (callout) over the exit's message (caption monospaced, secondary, at most
    /// `ExitRowText.messageLineLimit` lines), behind an error glyph; Retry's slot at the trailing edge, centred on the
    /// title's line. The slot is always reserved: whether the surface offers Retry isn't part of the layout.
    static func exit(id: String, title: String, message: String?, version: Int, context: TranscriptLayoutContext) -> RowLayout {
        let inset = TranscriptRowInsets.standard
        let glyphSize = TranscriptType.size(.body, bodySize: context.bodySize)
        let titleFont = TranscriptFonts.system(size: TranscriptType.size(.callout, bodySize: context.bodySize))
        let retryTitle = TextLayout(TranscriptText.plain(String(localized: "Retry", bundle: .module),
                                                         font: TranscriptFonts.system(size: glyphSize)),
                                    x: 0, width: .greatestFiniteMagnitude, lineSpacing: 0)
        let retryWidth = (retryTitle.lines.first?.width ?? 0) + retryBezelWidth
        let textX = glyphSize * symbolWidthRatio + Double(Spacing.m)
        let columnWidth = max(context.width - textX - 2 * Double(Spacing.m) - retryWidth, 1)
        let titleText = TextLayout(TranscriptText.plain(title, font: titleFont), x: 0, width: columnWidth, lineSpacing: 0)
        let titleLine = titleText.lines.first.map { $0.bottom - $0.top } ?? glyphSize
        // Retry centred on the title's first line may reach above it: the content moves down by that much.
        let shift = max((retryHeight - titleLine) / 2, 0)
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
        let glyph = SymbolSlot(name: "exclamationmark.triangle.fill",
                               rect: CGRect(x: 0, y: shift, width: glyphSize * symbolWidthRatio, height: titleLine), tint: .error)
        let piece = PieceLayout(texts: texts, quoteBar: nil, height: height, decorations: [.symbol(glyph), .retry(retry)])
        return RowLayout(id: id, version: version, context: context,
                         pieces: [.init(layout: piece, origin: CGPoint(x: 0, y: inset), quoteBarAbove: 0)],
                         height: inset + height + inset,
                         regions: [AccessibleRegion(id: nil, rect: CGRect(x: 0, y: inset, width: retry.minX, height: height),
                                                    text: label)])
    }

    // MARK: Activity

    /// The live line while the agent works: the spinner, what the agent is doing (callout secondary, one line,
    /// truncated in the middle) and, from `TurnActivityRules.elapsedThreshold` on, the turn's time (tertiary, drawn by the
    /// cell each second in its slot, so a tick lays nothing out). At least `TurnActivityMetrics.contentHeight` tall.
    static func activity(_ activity: TurnActivity, version: Int, context: TranscriptLayoutContext) -> RowLayout {
        let inset = TranscriptRowInsets.standard
        let size = TranscriptType.size(.callout, bodySize: context.bodySize)
        let font = TranscriptFonts.system(size: size)
        let spacing = Double(Spacing.s)
        let mark = TurnActivityMetrics.markSize
        let elapsedReserve: Double
        if activity.startedAt != nil {
            let sample = TextLayout(TranscriptText.plain(elapsedSample, font: TranscriptFonts.monospacedDigits(font)), x: 0,
                                    width: .greatestFiniteMagnitude, lineSpacing: 0)
            elapsedReserve = spacing + (sample.lines.first?.width ?? 0)
        } else {
            elapsedReserve = 0
        }
        let textX = mark + spacing
        let words = TurnActivityRules.text(activity.status)
        let text = TextLayout(TranscriptText.plain(words, font: font, role: .secondary), x: 0,
                              width: max(context.width - textX - elapsedReserve, 1), lineSpacing: 0, maxLines: 1,
                              truncation: .middle)
        let height = max(TurnActivityMetrics.contentHeight, text.height)
        let textY = (height - text.height) / 2
        var decorations: [PieceLayout.Decoration] = [
            .spinner(CGRect(x: 0, y: (height - mark) / 2, width: mark, height: mark)),
        ]
        if let start = activity.startedAt, let line = text.lines.first {
            decorations.append(.elapsed(ElapsedSlot(x: textX + PromptLayout.inkWidth(text) + spacing,
                                                    baseline: textY + line.origin.y, fontSize: size, start: start)))
        }
        let piece = PieceLayout(texts: [.init(layout: text, origin: CGPoint(x: textX, y: textY), role: .body)], quoteBar: nil,
                                height: height, decorations: decorations)
        return RowLayout(id: TurnActivity.rowID, version: version, context: context,
                         pieces: [.init(layout: piece, origin: CGPoint(x: 0, y: inset), quoteBarAbove: 0)],
                         height: inset + height + inset,
                         regions: [AccessibleRegion(id: TurnActivity.rowID,
                                                    rect: CGRect(x: 0, y: inset, width: context.width, height: height),
                                                    text: words)])
    }
}
