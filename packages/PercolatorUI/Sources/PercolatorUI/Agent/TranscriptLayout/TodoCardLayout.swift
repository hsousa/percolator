import CoreGraphics
import Foundation

/// The task card (#363, `TodoCard`): a rounded, bordered card as wide as its widest line (`minWidth`...`maxWidth`) (`.quaternaryHalf` fill, `.quaternary` border, radius
/// `ToolLayout.cornerRadius`) holding a header ("2 of 5 tasks done", chevron) and, under it, one line per task: status
/// glyph + its text (callout, wrapped). The list is a fold of `card.expansionKey` (open while tasks are open, closed
/// once all are done), so the header collapses it and a toggle lays nothing out.
enum TodoCardLayout {
    /// The status glyph's box: the spinner's size, so every state lines the text up the same.
    static let glyphBox = ToolLayout.spinnerSize
    /// The card hugs its widest line (task names are short): at least `minWidth`, at most `maxWidth` (or the column),
    /// longer tasks wrap inside it.
    static let minWidth = 280.0
    static let maxWidth = 520.0

    static func make(_ card: TodoCard, version: Int, context: TranscriptLayoutContext) -> RowLayout {
        let inset = TranscriptRowInsets.standard
        let padding = Double(Spacing.m)
        let gap = Double(Spacing.s)
        let callout = TranscriptType.size(.callout, bodySize: context.bodySize)
        let font = TranscriptFonts.system(size: callout)
        let chevronSize = TranscriptType.size(.caption2, bodySize: context.bodySize)
        let textX = glyphBox + gap
        let label = String(localized: "\(card.doneCount) of \(card.items.count) tasks done", bundle: .module)
        let titleString = TranscriptText.plain(label, font: TranscriptFonts.monospacedDigits(font), role: .secondary)
        let words = card.items.map { $0.status == .inProgress ? $0.activeForm : $0.content }
        // Widest unwrapped line: the header (with its chevron) or a task.
        let natural = ([natural(titleString) + chevronSize + gap]
            + words.map { natural(TranscriptText.plain($0, font: font)) }).max() ?? 0
        let width = min(context.width, max(minWidth, min(maxWidth, textX + natural + 2 * padding)))
        let inner = max(width - 2 * padding, 1)
        var build = ToolLayout.Build(top: inset)

        // Header: glyph, count, chevron.
        let title = TextLayout(titleString, x: 0, width: max(inner - textX - chevronSize - gap, 1), lineSpacing: 0, maxLines: 1,
                               truncation: .end)
        let headerHeight = max(glyphBox, title.height)
        let headerGlyph = card.allDone
            ? SymbolSlot(name: "checkmark.circle.fill", rect: glyphRect(lineHeight: headerHeight), tint: .accent, pointSize: callout)
            : SymbolSlot(name: "checklist", rect: glyphRect(lineHeight: headerHeight), tint: .secondary, pointSize: callout)
        let header = PieceLayout(texts: [.init(layout: title, origin: CGPoint(x: glyphBox + gap, y: (headerHeight - title.height) / 2),
                                               role: .chrome)],
                                 quoteBar: nil, height: headerHeight, decorations: [.symbol(headerGlyph)])
        let headerTop = inset + padding
        build.add(header, at: CGPoint(x: padding, y: headerTop))
        let headerBottom = headerTop + headerHeight

        // One line per task.
        var y = headerBottom + gap
        var rowRegions: [AccessibleRegion] = []
        for (index, item) in card.items.enumerated() {
            if index > 0 { y += Double(Spacing.xs) }
            let words = words[index]
            let role: TextRole = item.status == .completed ? .secondary : .primary
            let text = TextLayout(TranscriptText.plain(words, font: font, role: role), x: 0, width: max(inner - textX, 1),
                                  lineSpacing: 0)
            let firstLine = text.lines.first.map { $0.ascent + $0.descent } ?? text.height
            let lineHeight = max(glyphBox, firstLine)
            let textY = (lineHeight - firstLine) / 2
            let piece = PieceLayout(texts: [.init(layout: text, origin: CGPoint(x: textX, y: textY), role: .body)], quoteBar: nil,
                                    height: max(lineHeight, textY + text.height),
                                    decorations: [glyph(item.status, live: card.isLive, lineHeight: lineHeight, pointSize: callout)])
            build.add(piece, at: CGPoint(x: padding, y: y))
            rowRegions.append(AccessibleRegion(id: "todo-row-\(index)",
                                               rect: CGRect(x: padding, y: y, width: inner, height: piece.height),
                                               text: spoken(item.status, words)))
            y += piece.height
        }
        let listEnd = y
        let cardBottom = listEnd + padding
        let toggle = CGRect(x: 0, y: inset, width: width, height: headerBottom - inset + gap / 2)
        build.folds.append(Fold(key: card.expansionKey, expandsByDefault: card.expandsByDefault, start: headerBottom, end: listEnd,
                                toggle: toggle,
                                chevron: CGRect(x: width - padding - chevronSize,
                                                y: headerTop + (headerHeight - chevronSize) / 2, width: chevronSize, height: chevronSize)))
        let box = CGRect(x: 0, y: inset, width: width, height: cardBottom - inset)
        build.backdrops.append(.init(rect: box, radius: ToolLayout.cornerRadius, kind: .fill(.quaternaryHalf)))
        build.backdrops.append(.init(rect: box, radius: ToolLayout.cornerRadius, kind: .border(.quaternary)))
        build.regions.append(AccessibleRegion(id: TodoCard.rowID, rect: toggle, text: label, kind: .toggle, key: card.expansionKey))
        build.regions += rowRegions
        return build.row(id: TodoCard.rowID, version: version, context: context, height: cardBottom + inset)
    }

    /// `string` on one line: its width.
    private static func natural(_ string: NSAttributedString) -> Double {
        let line = TextLayout(string, x: 0, width: .greatestFiniteMagnitude, lineSpacing: 0, maxLines: 1)
        return ceil(line.lines.first?.width ?? 0)
    }

    /// The glyph box centred on a line `lineHeight` tall.
    private static func glyphRect(lineHeight: Double) -> CGRect {
        CGRect(x: 0, y: (lineHeight - glyphBox) / 2, width: glyphBox, height: glyphBox)
    }

    /// Spinner while it runs live; a still half circle on a finished turn's card (never looks running); dashed circle
    /// pending; check done.
    private static func glyph(_ status: TodoItem.Status, live: Bool, lineHeight: Double, pointSize: Double) -> PieceLayout.Decoration {
        let rect = glyphRect(lineHeight: lineHeight)
        switch status {
        case .inProgress where live: return .spinner(rect)
        case .inProgress: return .symbol(SymbolSlot(name: "circle.lefthalf.filled", rect: rect, tint: .secondary, pointSize: pointSize))
        case .pending: return .symbol(SymbolSlot(name: "circle.dashed", rect: rect, tint: .tertiary, pointSize: pointSize))
        case .completed: return .symbol(SymbolSlot(name: "checkmark.circle.fill", rect: rect, tint: .secondary, pointSize: pointSize))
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
