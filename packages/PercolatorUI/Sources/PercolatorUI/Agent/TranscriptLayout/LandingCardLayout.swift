import CoreGraphics
import Foundation
import PercolatorProtocol

/// The merge queue's card (#1607, `LandingCard`), a card (`CardFrame`) as wide as its widest line (the card's min...max): in
/// the band the mark, what happened and the commit; under it the commits or the reason, the times, and room for Details,
/// which the cell places when its surface opens it. Always open: it folds nothing.
enum LandingCardLayout {
    static func make(id: String, landing: LandingSummary, card: LandingCard, version: Int, context: TranscriptLayoutContext) -> RowLayout {
        let frame = CardFrame(context: context)
        let line = frame.line, padding = frame.padding
        let size = context.bodySize
        let metadata = TranscriptType.size(.metadata, bodySize: size)
        let titleString = TranscriptText.plain(card.title, font: TranscriptFonts.semibold(size: size), role: .primary)
        let commitString = TranscriptText.plain(card.commit, font: TranscriptFonts.monospaced(size: metadata), role: .secondary)
        let strings = card.lines.map { entry in
            entry.role == .main
                ? TranscriptText.plain(entry.text, font: TranscriptFonts.system(size: size), role: .primary)
                : TranscriptText.plain(entry.text, font: TranscriptFonts.monospacedDigits(TranscriptFonts.system(size: metadata)), role: .secondary)
        }
        let commitWidth = natural(commitString)
        let widest = ([natural(titleString) + line.gap + commitWidth] + strings.map(natural)).max() ?? 0
        let width = frame.hugging(natural: line.textX + widest, column: context.width)
        let inner = max(width - 2 * padding, 1)
        var build = ToolLayout.Build(top: 0)

        // Header: mark, title, commit, in the band.
        let commit = TextLayout(commitString, x: 0, width: .greatestFiniteMagnitude, lineSpacing: 0, maxLines: 1)
        let title = TextLayout(titleString, x: 0, width: max(inner - line.textX - line.gap - commitWidth, 1), lineSpacing: 0)
        let titleLine = title.lines.first.map { $0.bottom - $0.top } ?? title.height
        let titleY = line.textTop(lineHeight: titleLine), midY = titleY + titleLine / 2
        let headerHeight = max(line.slot, titleY + title.height)
        build.add(PieceLayout(
            texts: [
                .init(layout: title, origin: CGPoint(x: line.textX, y: titleY), role: .body),
                .init(layout: commit, origin: CGPoint(x: inner - commitWidth, y: midY - commit.height / 2), role: .body),
            ],
            quoteBar: nil, height: headerHeight, decorations: [line.mark(card.symbol, tint: card.tint, midY: midY)]), at: CGPoint(x: padding, y: padding))
        let band = frame.bandHeight(header: headerHeight)

        var y = band + padding
        for (index, string) in strings.enumerated() {
            if index > 0 { y += Double(Spacing.xs) }
            let text = TextLayout(string, x: 0, width: max(inner - line.textX, 1), lineSpacing: 0)
            build.add(PieceLayout(texts: [.init(layout: text, origin: .zero, role: .body)], quoteBar: nil, height: text.height),
                      at: CGPoint(x: frame.textX, y: y))
            y += text.height
        }
        if card.hasDetails {
            y += Double(Spacing.m)
            // Touch: the card's width and a finger's height; else the button takes its own width.
            let touch = Double(context.rowStyle.requestCard.minHitTarget)
            let height = max(touch, StatusRowLayout.retryHeight)
            let left = touch > 0 ? padding : frame.textX
            build.add(PieceLayout(texts: [], quoteBar: nil, height: height, decorations: [
                .landingDetails(CGRect(x: 0, y: 0, width: width - padding - left, height: height), landing),
            ]), at: CGPoint(x: left, y: y))
            y += height
        }
        let box = CGRect(x: 0, y: 0, width: width, height: y + padding)
        build.backdrops += frame.backdrops(box: box, band: band)
        build.regions.append(AccessibleRegion(id: "landing-card-\(card.kind.rawValue)", rect: box, text: card.accessibilityLabel))
        return build.row(id: id, version: version, context: context, height: box.maxY)
    }

    /// `string` on one line: its width.
    private static func natural(_ string: NSAttributedString) -> Double {
        ceil(TextLayout(string, x: 0, width: .greatestFiniteMagnitude, lineSpacing: 0, maxLines: 1).lines.first?.width ?? 0)
    }
}
