import CoreGraphics
import CoreText
import Foundation
import PercolatorProtocol

/// The notes card in a prompt bubble (#1645, `PromptNotesCard`): the message (clamped like a prompt's), each address over
/// its notes, and Show details. A note is a line (`LineGeometry`: its number the mark), its element under its text, what the
/// agent got under that in a fold; every note's fold has one key, so one toggle opens them all. The bubble is a backdrop
/// (it follows the folds) hugging what shows closed. Laid out from x = 0; `PromptLayout` places it.
enum PromptNotesLayout {
    static func make(_ card: PromptNotesCard, id: String, maxWidth: Double, context: TranscriptLayoutContext) -> RowLayout {
        typealias Metrics = PromptBubbleMetrics
        let size = context.bodySize
        let line = LineGeometry(context: context)
        let body = TranscriptFonts.system(size: size)
        let small = TranscriptFonts.system(size: TranscriptType.size(.metadata, bodySize: size))
        let code = TranscriptFonts.monospaced(size: TranscriptType.size(.caption, bodySize: size))
        let widest = max(maxWidth - 2 * Metrics.horizontalPadding, 1)
        let lineSpacing = TranscriptType.lineSpacing(bodySize: size)
        let detailsKey = PromptNotesKeys.details(id)

        func text(_ string: String, _ font: CTFont, _ role: TextRole = .primary, width: Double, lineSpacing: Double = 0,
                  maxLines: Int = .max) -> TextLayout {
            TextLayout(TranscriptText.plain(string, font: font, role: role), x: 0, width: max(width, 1), lineSpacing: lineSpacing,
                       maxLines: maxLines)
        }

        // What shows closed decides the width; the details wrap in it.
        let message = card.message.map { text($0, body, width: widest, lineSpacing: lineSpacing) }
        let titles = card.sections.map { section in section.title.map { text($0, small, .secondary, width: widest, maxLines: 1) } }
        let noteWidth = widest - line.textX
        let notes = card.sections.map { section in
            section.notes.map { note in
                (note: note, words: note.text.isEmpty ? nil : text(note.text, body, width: noteWidth, lineSpacing: lineSpacing),
                 caption: note.caption.map { text($0, small, .secondary, width: noteWidth) })
            }
        }
        var natural = message.map(PromptLayout.inkWidth) ?? 0
        if let message, message.height > Metrics.clampHeight {
            let labels = ToolLayout.clampLabels(context: context)
            natural = max(natural, PromptLayout.inkWidth(labels.more), PromptLayout.inkWidth(labels.less))
        }
        for title in titles.compactMap(\.self) { natural = max(natural, PromptLayout.inkWidth(title)) }
        for entry in notes.joined() {
            for layout in [entry.words, entry.caption].compactMap(\.self) { natural = max(natural, line.textX + PromptLayout.inkWidth(layout)) }
        }
        // Details get the card archetype's least width, so code doesn't wrap in a sliver.
        if card.hasDetails { natural = max(natural, Double(context.rowStyle.card.minWidth) - 2 * Metrics.horizontalPadding) }
        let inner = min(natural.rounded(.up), widest)
        let width = inner + 2 * Metrics.horizontalPadding
        let left = Metrics.horizontalPadding

        var build = ToolLayout.Build(top: 0)
        var y = Metrics.verticalPadding
        func add(_ layout: TextLayout, x: Double, role: PieceLayout.Role = .body, decorations: [PieceLayout.Decoration] = [],
                 shownWhen: FoldCondition? = nil) {
            build.add(PieceLayout(texts: [.init(layout: layout, origin: .zero, role: role)], quoteBar: nil, height: layout.height,
                                  decorations: decorations), at: CGPoint(x: x, y: y), shownWhen: shownWhen)
        }
        func region(_ words: String, height: Double) {
            build.regions.append(AccessibleRegion(id: nil, rect: CGRect(x: left, y: y, width: inner, height: height), text: words))
        }

        if let message {
            var column = context
            column.width = width
            y = ToolLayout.clamp(message, x: left, top: y, cap: Metrics.clampHeight, key: PromptNotesKeys.message(id),
                                 toggleID: "prompt-show-more-\(id)", context: column, into: &build)
        }
        for index in card.sections.indices {
            if index > 0 || message != nil { y += Double(Spacing.l) }
            if let title = titles[index] {
                region(title.string.string, height: title.height)
                add(title, x: left)
                y += title.height + Double(Spacing.s)
            }
            for (position, entry) in notes[index].enumerated() {
                if position > 0 { y += Double(Spacing.m) }
                note(entry.note, words: entry.words, caption: entry.caption)
            }
        }

        func note(_ note: PromptNotesCard.Note, words: TextLayout?, caption: TextLayout?) {
            let top = y
            let first = words ?? caption
            let firstLine = first?.lines.first.map { $0.bottom - $0.top } ?? 0
            let textTop = line.textTop(lineHeight: firstLine)
            build.add(PieceLayout(texts: [], quoteBar: nil, height: line.slot,
                                  decorations: [line.mark(note.symbol, midY: max(line.slot, firstLine) / 2)]), at: CGPoint(x: left, y: y))
            y += textTop
            if let words {
                add(words, x: left + line.textX)
                y += words.height
            }
            if let caption {
                if words != nil { y += Double(Spacing.xxs) }
                add(caption, x: left + line.textX)
                y += caption.height
            }
            y = max(y, top + line.slot)
            build.regions.append(AccessibleRegion(id: nil, rect: CGRect(x: left, y: top, width: inner, height: y - top),
                                                  text: note.accessibilityLabel))
            guard !note.details.isEmpty else { return }
            let start = y
            for detail in note.details {
                y += Double(Spacing.s)
                let name = text(detail.name, small, .secondary, width: inner - line.textX)
                let value = text(detail.text, code, width: inner - line.textX)
                region("\(detail.name): \(detail.text)", height: name.height + value.height)
                add(name, x: left + line.textX, role: .chrome)
                y += name.height
                add(value, x: left + line.textX)
                y += value.height
            }
            build.folds.append(Fold(key: detailsKey, expandsByDefault: false, start: start, end: y, toggle: .zero))
        }

        if card.hasDetails {
            y += Double(Spacing.m)
            let label = TranscriptFonts.system(size: TranscriptType.size(.callout, bodySize: size))
            let show = text(PromptNotesKeys.showDetails, label, .secondary, width: inner, maxLines: 1)
            let hide = text(PromptNotesKeys.hideDetails, label, .secondary, width: inner, maxLines: 1)
            add(show, x: left, role: .chrome, shownWhen: FoldCondition(key: detailsKey, expanded: false))
            add(hide, x: left, role: .chrome, shownWhen: FoldCondition(key: detailsKey, expanded: true))
            // The bubble's whole foot: a finger's height, and nothing else is there.
            let height = max(show.height, hide.height)
            let toggle = CGRect(x: 0, y: y - Double(Spacing.xs), width: width, height: height + Double(Spacing.xs) + Metrics.verticalPadding)
            build.folds = build.folds.map { fold in
                fold.key == detailsKey ? Fold(key: fold.key, expandsByDefault: false, start: fold.start, end: fold.end, toggle: toggle) : fold
            }
            build.regions.append(AccessibleRegion(id: "prompt-details-\(id)", rect: toggle, text: PromptNotesKeys.hideDetails,
                                                  kind: .toggle, collapsedText: PromptNotesKeys.showDetails, key: detailsKey))
            y += height
        }
        y += Metrics.verticalPadding
        let bubble = CGRect(x: 0, y: 0, width: width, height: y)
        build.backdrops.append(.init(rect: bubble, radius: Metrics.cornerRadius, kind: .fill(.bubble)))
        build.regions.insert(AccessibleRegion(id: "prompt-bubble-\(id)", rect: bubble, text: card.summary, kind: .container), at: 0)
        return build.row(id: id, version: 0, context: context, height: y)
    }
}
