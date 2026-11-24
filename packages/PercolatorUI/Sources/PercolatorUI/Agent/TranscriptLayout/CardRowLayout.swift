import CoreGraphics
import CoreText
import Foundation
import PercolatorClient
import PercolatorProtocol

/// The transcript's cards on the layout core (#742): unrecognized output (`RawJSONTile`) and a question
/// record (`QuestionRecordBlock`, #939), between the standard insets.
enum CardRowLayout {
    // MARK: Unrecognized output

    /// Most of an unrecognized payload's pretty JSON laid out (UTF-16 units); past it, an ellipsis line.
    static let maxNoticeCharacters = 20_000

    /// `value` pretty-printed, cut at a line end within `maxNoticeCharacters` (else at the cap) with `…` below.
    static func noticeText(_ value: JSONValue) -> String {
        let text = value.prettyPrinted
        guard text.utf16.count > maxNoticeCharacters else { return text }
        let capped = String(text.utf16.prefix(maxNoticeCharacters)) ?? String(text.prefix(maxNoticeCharacters / 2))
        let cut = capped.lastIndex(of: "\n").map { String(capped[..<$0]) } ?? capped
        return cut + "\n…"
    }

    /// "Unrecognized output" (caption) over the pretty-printed JSON (caption mono), both primary (#813), on a
    /// half-quaternary tile, `RawJSONTileMetrics.padding` in; JSON past `maxBodyHeight` folds under Show more
    /// (`<id>#output`), the tile following the fold. At most `maxNoticeCharacters` of it lays out.
    static func notice(id: String, value: JSONValue, version: Int, context: TranscriptLayoutContext) -> RowLayout {
        let inset = TranscriptRowInsets.standard
        let padding = Double(RawJSONTileMetrics.padding)
        let width = max(context.width - 2 * padding, 1)
        let captionSize = TranscriptType.size(.caption, bodySize: context.bodySize)
        let captionString = String(localized: "Unrecognized output", bundle: .module)
        let caption = TextLayout(TranscriptText.plain(captionString, font: TranscriptFonts.system(size: captionSize),
                                                      role: .primary), x: 0, width: width, lineSpacing: 0)
        var build = ToolLayout.Build(top: inset)
        build.add(PieceLayout(texts: [.init(layout: caption, origin: .zero, role: .chrome)], quoteBar: nil,
                              height: caption.height), at: CGPoint(x: padding, y: inset + padding))
        build.regions.append(AccessibleRegion(id: nil, rect: CGRect(x: padding, y: inset + padding, width: width,
                                                                   height: caption.height), text: captionString))
        let json = TextLayout(TranscriptText.plain(noticeText(value), font: TranscriptFonts.monospaced(size: captionSize),
                                                   role: .primary), x: 0, width: width, lineSpacing: 0)
        let top = inset + padding + caption.height + Double(RawJSONTileMetrics.spacing)
        let bottom = ToolLayout.clamp(json, x: padding, top: top, cap: RawJSONTileMetrics.maxBodyHeight,
                                      key: id + ToolLayout.outputSuffix, toggleID: "notice-output-\(id)", context: context,
                                      into: &build) + padding
        build.backdrops.append(.init(rect: CGRect(x: 0, y: inset, width: context.width, height: bottom - inset),
                                     radius: ToolLayout.cornerRadius, kind: .fill(.quaternaryHalf)))
        return build.row(id: id, version: version, context: context, height: bottom + inset)
    }

    // MARK: Question records (#939)

    /// A finished `AskUserQuestion` (`QuestionRecord`) on a half-quaternary tile (`QuestionRecordMetrics`): its status
    /// symbol and title (metadata, secondary) with Show/Hide question(s) (metadata, accent) trailing. Collapsed (the
    /// row's own key, an inverted band): per entry its question (callout, secondary), ↳ the shown answer (prose) and the
    /// note. Expanded (a normal band): each question as its card, read-only (`readOnlyCard`).
    static func record(_ tool: ToolRow, record: QuestionRecord, version: Int, context: TranscriptLayoutContext) -> RowLayout {
        typealias Metrics = QuestionRecordMetrics
        let inset = TranscriptRowInsets.standard
        let meta = TranscriptType.size(.metadata, bodySize: context.bodySize)
        let callout = TranscriptType.size(.callout, bodySize: context.bodySize)
        let prose = context.bodySize
        let left = Metrics.paddingH
        let inner = max(context.width - 2 * Metrics.paddingH, 1)
        let textX = left + Metrics.textInset
        let textWidth = max(inner - Metrics.textInset, 1)
        var build = ToolLayout.Build(top: inset)
        func text(_ layout: TextLayout, role: PieceLayout.Role = .body, at origin: CGPoint, opacity: Double = 1,
                  shownWhen: FoldCondition? = nil) {
            build.add(PieceLayout(texts: [.init(layout: layout, origin: .zero, role: role)], quoteBar: nil, height: layout.height),
                      at: origin, opacity: opacity, shownWhen: shownWhen)
        }

        // Header line: symbol, title, toggle.
        var y = inset + Metrics.paddingTop
        let titleString = QuestionRecord.title(record.outcome, count: record.entries.count)
        let title = plain(titleString, size: meta, width: textWidth)
        let show = plain(QuestionRecord.toggleTitle(expanded: false, count: record.entries.count), size: meta, role: .link,
                         width: .greatestFiniteMagnitude)
        let hide = plain(QuestionRecord.toggleTitle(expanded: true, count: record.entries.count), size: meta, role: .link,
                         width: .greatestFiniteMagnitude)
        let lineHeight = max(title.height, Metrics.iconSize)
        let (symbol, tint) = Metrics.symbol(record.outcome)
        let iconRect = CGRect(x: 0, y: 0, width: Metrics.iconSize, height: Metrics.iconSize)
        build.add(PieceLayout(texts: [], quoteBar: nil, height: Metrics.iconSize, decorations: [
            .symbol(SymbolSlot(name: symbol, rect: iconRect, tint: tint, pointSize: Metrics.iconSize)),
        ]), at: CGPoint(x: left, y: y + (lineHeight - Metrics.iconSize) / 2))
        let titleRect = CGRect(x: textX, y: y + (lineHeight - title.height) / 2, width: title.lines.first?.width ?? 0,
                               height: title.height)
        text(title, role: .chrome, at: titleRect.origin)
        let chevronSize = TranscriptType.size(.caption2, bodySize: context.bodySize)
        let labelWidth = max(show.lines.first?.width ?? 0, hide.lines.first?.width ?? 0)
        let chevron = CGRect(x: left + inner - chevronSize, y: y + (lineHeight - chevronSize) / 2, width: chevronSize,
                             height: chevronSize)
        let labelX = chevron.minX - Double(Spacing.xs) - labelWidth
        for (layout, expanded) in [(show, false), (hide, true)] {
            text(layout, role: .chrome, at: CGPoint(x: labelX + labelWidth - (layout.lines.first?.width ?? 0),
                                                    y: y + (lineHeight - layout.height) / 2),
                 shownWhen: FoldCondition(key: tool.id, expanded: expanded))
        }
        let toggle = CGRect(x: labelX, y: y, width: chevron.maxX - labelX, height: lineHeight)
        build.regions.append(AccessibleRegion(id: "question-record-toggle-\(tool.id)", rect: toggle,
                                              text: hide.string.string, kind: .toggle,
                                              collapsedText: show.string.string, key: tool.id))
        y += lineHeight

        // Collapsed: the compact entries.
        let compactStart = y
        for (index, entry) in record.entries.enumerated() {
            y += Metrics.entrySpacing
            let question = inline(entry.question, size: callout, role: .secondary, width: textWidth)
            text(question, at: CGPoint(x: textX, y: y))
            build.regions.append(AccessibleRegion(id: "answered-question-\(tool.id)-\(index)",
                                                  rect: CGRect(x: textX, y: y, width: textWidth, height: question.height),
                                                  text: InlineMarkdown.plainText(entry.question)))
            y += question.height
            if let shown = entry.shownAnswer {
                y += Metrics.lineGap
                let answerX = textX + Metrics.answerIconWidth + Metrics.answerIconGap
                let answer = inline(shown, size: prose, role: .primary, width: max(left + inner - answerX, 1))
                let arrowHeight = answer.lines.first.map { $0.bottom - $0.top } ?? prose
                build.add(PieceLayout(texts: [], quoteBar: nil, height: arrowHeight, decorations: [
                    .symbol(SymbolSlot(name: "arrow.turn.down.right",
                                       rect: CGRect(x: 0, y: 0, width: Metrics.answerIconWidth, height: arrowHeight),
                                       tint: .tertiary, pointSize: prose * 0.8)),
                ]), at: CGPoint(x: textX, y: y))
                text(answer, at: CGPoint(x: answerX, y: y))
                build.regions.append(AccessibleRegion(id: "answered-answer-\(tool.id)-\(index)",
                                                      rect: CGRect(x: textX, y: y, width: textWidth, height: answer.height),
                                                      text: InlineMarkdown.plainText(shown)))
                y += answer.height
            }
            if let notes = entry.notes {
                y += Metrics.lineGap
                let string = String(localized: "Note: \(notes)", bundle: .module)
                let layout = plain(string, size: callout, width: textWidth)
                text(layout, at: CGPoint(x: textX, y: y))
                build.regions.append(AccessibleRegion(id: "answered-notes-\(tool.id)-\(index)",
                                                      rect: CGRect(x: textX, y: y, width: textWidth, height: layout.height),
                                                      text: string))
                y += layout.height
            }
        }
        let compactEnd = y

        // Expanded: the cards.
        let cardsStart = y
        y += Metrics.cardsTop
        for (index, entry) in record.entries.enumerated() {
            if index > 0 { y += Metrics.cardSpacing }
            y = readOnlyCard(entry, key: "\(tool.id)-\(index)", dims: record.outcome == .answered, x: left, top: y,
                             width: inner, context: context, into: &build)
        }
        let cardsEnd = y
        build.folds.append(Fold(key: tool.id, expandsByDefault: false, start: compactStart, end: compactEnd, toggle: toggle,
                                inverted: true))
        build.folds.append(Fold(key: tool.id, expandsByDefault: false, start: cardsStart, end: cardsEnd, toggle: toggle,
                                chevron: chevron))

        let bottom = y + Metrics.paddingBottom
        let tile = CGRect(x: 0, y: inset, width: context.width, height: bottom - inset)
        build.backdrops.append(.init(rect: tile, radius: Metrics.cornerRadius, kind: .fill(.quaternaryHalf)))
        build.backdrops.append(.init(rect: tile, radius: Metrics.cornerRadius, kind: .border(.quaternary)))
        build.regions.insert(AccessibleRegion(id: "question-record-\(tool.id)", rect: tile, text: titleString,
                                              kind: .container, textRect: titleRect), at: 0)
        return build.row(id: tool.id, version: version, context: context, height: bottom + inset)
    }

    /// One question as the live card draws it, read-only (`QuestionRecordBlock`'s twin): eyebrow (caption semibold,
    /// uppercase) and question (prose) over hairline-separated option rows (mark, label, Recommended, description), the
    /// typed answer as a chosen Other row, the note and the sent preview. Answered, the options not chosen dim.
    /// Returns the bottom.
    private static func readOnlyCard(_ entry: QuestionRecord.Entry, key: String, dims: Bool, x: Double,
                                     top: Double, width: Double, context: TranscriptLayoutContext,
                                     into build: inout ToolLayout.Build) -> Double {
        typealias Metrics = QuestionRecordMetrics
        let pad = Metrics.cardPaddingH
        let prose = context.bodySize
        let callout = TranscriptType.size(.callout, bodySize: context.bodySize)
        let caption = TranscriptType.size(.caption, bodySize: context.bodySize)
        let contentWidth = max(width - 2 * pad, 1)
        var y = top
        func place(_ layout: TextLayout, at origin: CGPoint, opacity: Double = 1) {
            build.add(PieceLayout(texts: [.init(layout: layout, origin: .zero, role: .body)], quoteBar: nil, height: layout.height),
                      at: origin, opacity: opacity)
        }
        func rule() {
            build.add(PieceLayout(texts: [], quoteBar: nil, height: 1, decorations: [.rule(CGRect(x: 0, y: 0, width: width, height: 1))]),
                      at: CGPoint(x: x, y: y))
        }

        // Header band.
        y += Metrics.cardHeaderPaddingV
        if let header = entry.header, !header.isEmpty {
            let eyebrow = TextLayout(TranscriptText.plain(header.uppercased(), font: TranscriptFonts.semibold(size: caption),
                                                          role: .secondary), x: 0, width: contentWidth, lineSpacing: 0)
            place(eyebrow, at: CGPoint(x: x + pad, y: y))
            y += eyebrow.height + Double(Spacing.xs)
        }
        let question = inline(entry.question, size: prose, role: .primary, width: contentWidth)
        place(question, at: CGPoint(x: x + pad, y: y))
        build.regions.append(AccessibleRegion(id: "record-question-\(key)",
                                              rect: CGRect(x: x + pad, y: y, width: contentWidth, height: question.height),
                                              text: InlineMarkdown.plainText(entry.question)))
        y += question.height + Metrics.cardHeaderPaddingV

        // Option rows, then Other.
        let labelX = x + pad + Metrics.markSize + Metrics.markGap
        let labelWidth = max(width - pad - (labelX - x), 1)
        func optionRow(label: String, recommended: Bool, detail: String?, chosen: Bool, regionID: String) {
            rule()
            y += 1 + Metrics.rowPaddingV
            let opacity = dims && !chosen ? Metrics.dimmedOpacity : 1
            let mark = Metrics.markSymbol(selected: chosen, multi: entry.multiSelect)
            build.add(PieceLayout(texts: [], quoteBar: nil, height: Metrics.markSize, decorations: [
                .symbol(SymbolSlot(name: mark, rect: CGRect(x: 0, y: 0, width: Metrics.markSize, height: Metrics.markSize),
                                   tint: chosen ? .accent : .tertiary, pointSize: Metrics.markSize * 0.85)),
            ]), at: CGPoint(x: x + pad, y: y), opacity: opacity)
            let labelLayout = inline(label, size: prose, role: .primary, width: labelWidth)
            place(labelLayout, at: CGPoint(x: labelX, y: y), opacity: opacity)
            build.regions.append(AccessibleRegion(id: regionID, rect: CGRect(x: labelX, y: y, width: labelWidth,
                                                                             height: labelLayout.height),
                                                  text: InlineMarkdown.plainText(label)))
            var bottom = y + labelLayout.height
            if recommended {
                let pill = TextLayout(TranscriptText.plain(String(localized: "Recommended", bundle: .module),
                                                           font: TranscriptFonts.semibold(size: caption), role: .link),
                                      x: 0, width: .greatestFiniteMagnitude, lineSpacing: 0)
                let last = labelLayout.lines.last
                let after = labelX + (last?.width ?? 0) + Double(Spacing.m)
                if after + (pill.lines.first?.width ?? 0) <= labelX + labelWidth, let last {
                    place(pill, at: CGPoint(x: after, y: y + last.top + (last.bottom - last.top - pill.height) / 2), opacity: opacity)
                } else {
                    place(pill, at: CGPoint(x: labelX, y: bottom), opacity: opacity)
                    bottom += pill.height
                }
            }
            if let detail, !detail.isEmpty {
                let layout = inline(detail, size: callout, role: .secondary, width: labelWidth)
                place(layout, at: CGPoint(x: labelX, y: bottom + Double(Spacing.xs)), opacity: opacity)
                bottom += Double(Spacing.xs) + layout.height
            }
            y = max(bottom, y + Metrics.markSize) + Metrics.rowPaddingV
        }
        for (optionIndex, option) in entry.options.enumerated() {
            optionRow(label: QuestionDraft.displayLabel(option.label), recommended: QuestionDraft.isRecommended(option.label),
                      detail: option.description, chosen: entry.chosen.contains(optionIndex),
                      regionID: "record-option-\(key)-\(optionIndex)")
        }
        if let other = entry.other {
            optionRow(label: other, recommended: false, detail: String(localized: "Your answer", bundle: .module), chosen: true,
                      regionID: "record-other-\(key)")
        }

        // The note.
        if let notes = entry.notes {
            rule()
            y += 1 + Metrics.rowPaddingV
            let label = TextLayout(TranscriptText.plain(String(localized: "Note", bundle: .module).uppercased(),
                                                        font: TranscriptFonts.semibold(size: caption), role: .secondary),
                                   x: 0, width: contentWidth, lineSpacing: 0)
            place(label, at: CGPoint(x: x + pad, y: y))
            y += label.height + Double(Spacing.xxs)
            let layout = plain(notes, size: callout, role: .primary, width: contentWidth)
            place(layout, at: CGPoint(x: x + pad, y: y))
            build.regions.append(AccessibleRegion(id: "record-notes-\(key)",
                                                  rect: CGRect(x: x + pad, y: y, width: contentWidth, height: layout.height),
                                                  text: notes))
            y += layout.height + Metrics.rowPaddingV
        }

        // The preview that was sent.
        if let preview = entry.preview {
            rule()
            y += 1 + Metrics.rowPaddingV
            y = previewBox(preview, regionID: "answered-preview-\(key)", x: x + pad, top: y, width: contentWidth,
                           context: context, into: &build) + Metrics.rowPaddingV
        }
        build.backdrops.append(.init(rect: CGRect(x: x, y: top, width: width, height: y - top), radius: Metrics.cardRadius,
                                     kind: .border(.quaternary)))
        return y
    }

    /// A preview box (`QuestionPreviewBox`): callout mono, never wrapped (wider than the card it scrolls sideways).
    /// Returns the bottom.
    private static func previewBox(_ preview: String, regionID: String, x: Double, top: Double, width: Double,
                                   context: TranscriptLayoutContext, into build: inout ToolLayout.Build) -> Double {
        let padding = Double(Spacing.m)
        let string = QuestionDraft.previewText(preview)
        let font = TranscriptFonts.monospaced(size: TranscriptType.size(.callout, bodySize: context.bodySize))
        let body = TextLayout(TranscriptText.plain(string.isEmpty ? " " : string, font: font), x: 0,
                              width: .greatestFiniteMagnitude, lineSpacing: 0)
        let boxHeight = body.height + 2 * padding
        let contentWidth = (body.lines.map(\.width).max() ?? 0) + 2 * padding
        if contentWidth > width + 0.5 {
            let frame = CGRect(x: 1, y: 1, width: width - 2, height: boxHeight - 2)
            let content = PieceLayout(texts: [.init(layout: body, origin: CGPoint(x: padding - 1, y: padding - 1), role: .body)],
                                      quoteBar: nil, height: frame.height)
            build.add(PieceLayout(texts: [], quoteBar: nil, height: boxHeight,
                                  decorations: [.clip(ClipSlot(rect: frame, contentWidth: contentWidth - 2, content: content))]),
                      at: CGPoint(x: x, y: top))
        } else {
            build.add(PieceLayout(texts: [.init(layout: body, origin: CGPoint(x: padding, y: padding), role: .body)],
                                  quoteBar: nil, height: boxHeight), at: CGPoint(x: x, y: top))
        }
        let box = CGRect(x: x, y: top, width: width, height: boxHeight)
        build.backdrops.append(.init(rect: box, radius: 6, kind: .fill(.quaternaryHalf)))
        build.regions.append(AccessibleRegion(id: regionID, rect: box, text: string))
        return box.maxY
    }

    // MARK: Text

    private static func plain(_ string: String, size: Double, role: TextRole = .secondary, width: Double) -> TextLayout {
        TextLayout(TranscriptText.plain(string, font: TranscriptFonts.system(size: size), role: role), x: 0,
                   width: width, lineSpacing: 0)
    }

    /// `string`'s inline Markdown (`InlineMarkdown`: code chips, emphasis, links) at `size` in `role`.
    private static func inline(_ string: String, size: Double, role: TextRole, width: Double) -> TextLayout {
        TextLayout(TranscriptText.attributed(InlineMarkdown.parse(string), fonts: TranscriptFonts.make(bodySize: size), role: role),
                   x: 0, width: width, lineSpacing: 0)
    }
}
