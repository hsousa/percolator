import CoreGraphics
import Foundation

/// The task card (#363, `TodoCard`), a card (`CardFrame`, #1441) as wide as its widest line (the card's min...max): a
/// header in the band ("2 of 5 tasks done", chevron) and, under it, one line per task: its status mark + its text (body
/// size, wrapped). Every mark is the line's (the slot, the glyph size; a running task's spinner too). The list is a fold
/// of `card.expansionKey` (open while tasks are open, closed once all are done), so the header collapses it to its band
/// and a toggle lays nothing out.
enum TodoCardLayout {
    static func make(_ card: TodoCard, version: Int, context: TranscriptLayoutContext) -> RowLayout {
        let frame = CardFrame(context: context)
        let line = frame.line
        let padding = frame.padding
        let gap = line.gap
        let size = context.bodySize
        let font = TranscriptFonts.system(size: size)
        let chevronSize = TranscriptType.size(.caption2, bodySize: context.bodySize)
        let label = String(localized: "\(card.doneCount) of \(card.items.count) tasks done", bundle: .module)
        let titleString = TranscriptText.plain(label, font: TranscriptFonts.monospacedDigits(font), role: .secondary)
        let words = card.items.map { $0.status == .inProgress ? $0.activeForm : $0.content }
        // Widest unwrapped line: the header (with its chevron) or a task.
        let natural = ([natural(titleString) + chevronSize + gap]
            + words.map { natural(TranscriptText.plain($0, font: font)) }).max() ?? 0
        let width = frame.hugging(natural: line.textX + natural, column: context.width)
        let inner = max(width - 2 * padding, 1)
        var build = ToolLayout.Build(top: 0)

        // Header: mark, count, chevron, in the band.
        let title = TextLayout(titleString, x: 0, width: max(inner - line.textX - chevronSize - gap, 1), lineSpacing: 0,
                               maxLines: 1, truncation: .end)
        let headerHeight = max(line.slot, title.height)
        let headerMark = card.allDone
            ? line.mark("checkmark.circle.fill", tint: .accent, midY: headerHeight / 2)
            : line.mark("checklist", midY: headerHeight / 2)
        let header = PieceLayout(texts: [.init(layout: title, origin: CGPoint(x: line.textX, y: (headerHeight - title.height) / 2),
                                               role: .chrome)],
                                 quoteBar: nil, height: headerHeight, decorations: [headerMark])
        let headerTop = padding
        build.add(header, at: CGPoint(x: padding, y: headerTop))
        let band = frame.bandHeight(header: headerHeight)

        // One line per task.
        var y = band + padding
        var rowRegions: [AccessibleRegion] = []
        for (index, item) in card.items.enumerated() {
            if index > 0 { y += Double(Spacing.xs) }
            let words = words[index]
            let role: TextRole = item.status == .completed ? .secondary : .primary
            let text = TextLayout(TranscriptText.plain(words, font: font, role: role), x: 0, width: max(inner - line.textX, 1),
                                  lineSpacing: 0)
            let firstLine = text.lines.first.map { $0.ascent + $0.descent } ?? text.height
            let lineHeight = max(line.slot, firstLine)
            let textY = (lineHeight - firstLine) / 2
            let piece = PieceLayout(texts: [.init(layout: text, origin: CGPoint(x: line.textX, y: textY), role: .body)],
                                    quoteBar: nil, height: max(lineHeight, textY + text.height),
                                    decorations: [mark(item.status, live: card.isLive, line: line, midY: lineHeight / 2)])
            build.add(piece, at: CGPoint(x: padding, y: y))
            rowRegions.append(AccessibleRegion(id: "todo-row-\(index)",
                                               rect: CGRect(x: padding, y: y, width: inner, height: piece.height),
                                               text: spoken(item.status, words)))
            y += piece.height
        }
        let cardBottom = y + padding
        let toggle = CGRect(x: 0, y: 0, width: width, height: band)
        build.folds.append(Fold(key: card.expansionKey, expandsByDefault: card.expandsByDefault, start: band, end: cardBottom,
                                toggle: toggle,
                                chevron: CGRect(x: width - padding - chevronSize,
                                                y: headerTop + (headerHeight - chevronSize) / 2, width: chevronSize, height: chevronSize)))
        build.backdrops += frame.backdrops(box: CGRect(x: 0, y: 0, width: width, height: cardBottom), band: band)
        build.regions.append(AccessibleRegion(id: TodoCard.rowID, rect: toggle, text: label, kind: .toggle, key: card.expansionKey))
        build.regions += rowRegions
        return build.row(id: TodoCard.rowID, version: version, context: context, height: cardBottom)
    }

    /// `string` on one line: its width.
    private static func natural(_ string: NSAttributedString) -> Double {
        let line = TextLayout(string, x: 0, width: .greatestFiniteMagnitude, lineSpacing: 0, maxLines: 1)
        return ceil(line.lines.first?.width ?? 0)
    }

    /// Spinner (at the glyph size) while it runs live; a still half circle on a finished turn's card (never looks
    /// running); dashed circle pending; check done.
    private static func mark(_ status: TodoItem.Status, live: Bool, line: LineGeometry, midY: Double) -> PieceLayout.Decoration {
        switch status {
        case .inProgress where live: .spinner(line.glyphRect(midY: midY))
        case .inProgress: line.mark("circle.lefthalf.filled", midY: midY)
        case .pending: line.mark("circle.dashed", tint: .tertiary, midY: midY)
        case .completed: line.mark("checkmark.circle.fill", midY: midY)
        }
    }

    /// What a task line reads as: its state, then its text.
    private static func spoken(_ status: TodoItem.Status, _ words: String) -> String {
        switch status {
        case .pending: String(localized: "Pending: \(words)", bundle: .module)
        case .inProgress: String(localized: "In progress: \(words)", bundle: .module)
        case .completed: String(localized: "Done: \(words)", bundle: .module)
        }
    }
}
