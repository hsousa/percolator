import CoreGraphics
import CoreText
import Foundation
import PercolatorClient
import PercolatorProtocol

/// The transcript's cards on the layout core (#742): unrecognized output (`RawJSONTile`) and an answered question
/// (`AnsweredQuestionsBlock`), between the standard insets.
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

    /// "Unrecognized output" (caption, secondary) over the pretty-printed JSON (caption mono, secondary) on a
    /// half-quaternary tile, `RawJSONTileMetrics.padding` in; JSON past `maxBodyHeight` folds under Show more
    /// (`<id>#output`), the tile following the fold. At most `maxNoticeCharacters` of it lays out.
    static func notice(id: String, value: JSONValue, version: Int, context: TranscriptLayoutContext) -> RowLayout {
        let inset = TranscriptRowInsets.standard
        let padding = Double(RawJSONTileMetrics.padding)
        let width = max(context.width - 2 * padding, 1)
        let captionSize = TranscriptType.size(.caption, bodySize: context.bodySize)
        let captionString = String(localized: "Unrecognized output", bundle: .module)
        let caption = TextLayout(TranscriptText.plain(captionString, font: TranscriptFonts.system(size: captionSize),
                                                      role: .secondary), x: 0, width: width, lineSpacing: 0)
        var build = ToolLayout.Build(top: inset)
        build.add(PieceLayout(texts: [.init(layout: caption, origin: .zero, role: .chrome)], quoteBar: nil,
                              height: caption.height), at: CGPoint(x: padding, y: inset + padding))
        build.regions.append(AccessibleRegion(id: nil, rect: CGRect(x: padding, y: inset + padding, width: width,
                                                                   height: caption.height), text: captionString))
        let json = TextLayout(TranscriptText.plain(noticeText(value), font: TranscriptFonts.monospaced(size: captionSize),
                                                   role: .secondary), x: 0, width: width, lineSpacing: 0)
        let top = inset + padding + caption.height + Double(RawJSONTileMetrics.spacing)
        let bottom = ToolLayout.clamp(json, x: padding, top: top, cap: RawJSONTileMetrics.maxBodyHeight,
                                      key: id + ToolLayout.outputSuffix, toggleID: "notice-output-\(id)", context: context,
                                      into: &build) + padding
        build.backdrops.append(.init(rect: CGRect(x: 0, y: inset, width: context.width, height: bottom - inset),
                                     radius: ToolLayout.cornerRadius, kind: .fill(.quaternaryHalf)))
        return build.row(id: id, version: version, context: context, height: bottom + inset)
    }

    // MARK: Answered questions

    /// A checkmark tile beside "Answered" (metadata, secondary) and each entry `AnsweredQuestionsMetrics.spacing`
    /// apart: its header (metadata, secondary), question (prose, secondary), arrow + answer (prose semibold), notes
    /// (prose, secondary) and a Preview toggle over the chosen option's preview (callout mono, never wrapped: wider than
    /// the card it scrolls sideways) on its own fold (`TranscriptRowState.previewKey`).
    static func answered(_ tool: ToolRow, entries: [AnsweredQuestions.Entry], version: Int,
                         context: TranscriptLayoutContext) -> RowLayout {
        typealias Metrics = AnsweredQuestionsMetrics
        let inset = TranscriptRowInsets.standard
        let meta = TranscriptType.size(.metadata, bodySize: context.bodySize)
        let prose = context.bodySize
        let x = Metrics.textInset
        let width = max(context.width - x, 1)
        var build = ToolLayout.Build(top: inset)
        let tile = Metrics.iconTile
        let tileRect = CGRect(x: 0, y: 0, width: tile, height: tile)
        build.add(PieceLayout(texts: [], quoteBar: nil, height: tile, decorations: [
            .fill(tileRect, radius: ToolLayout.tileRadius, .quaternary),
            .symbol(SymbolSlot(name: "checkmark.bubble", rect: tileRect, tint: .primary,
                               pointSize: TranscriptType.size(.caption, bodySize: context.bodySize))),
        ]), at: CGPoint(x: 0, y: inset))
        var y = inset
        func text(_ layout: TextLayout, role: PieceLayout.Role = .body, at origin: CGPoint) {
            build.add(PieceLayout(texts: [.init(layout: layout, origin: .zero, role: role)], quoteBar: nil,
                                  height: layout.height), at: origin)
        }
        let answeredString = String(localized: "Answered", bundle: .module)
        let answered = plain(answeredString, size: meta, width: width)
        text(answered, role: .chrome, at: CGPoint(x: x, y: y))
        y += answered.height
        for (index, entry) in entries.enumerated() {
            y += Metrics.spacing
            var lineGap = 0.0
            func next() { y += lineGap; lineGap = Double(Spacing.xs) }
            if let header = entry.header {
                next()
                let layout = inline(header, size: meta, role: .secondary, width: width)
                text(layout, at: CGPoint(x: x, y: y))
                build.regions.append(AccessibleRegion(id: nil, rect: CGRect(x: x, y: y, width: width, height: layout.height),
                                                      text: InlineMarkdown.plainText(header)))
                y += layout.height
            }
            next()
            let question = inline(entry.answer.question, size: prose, role: .secondary, width: width)
            text(question, at: CGPoint(x: x, y: y))
            build.regions.append(AccessibleRegion(id: "answered-question-\(tool.id)-\(index)",
                                                  rect: CGRect(x: x, y: y, width: width, height: question.height),
                                                  text: InlineMarkdown.plainText(entry.answer.question)))
            y += question.height
            next()
            let answerX = x + Metrics.answerIconWidth + Metrics.answerIconGap
            let answer = inline(entry.answer.answer, size: prose, role: .primary, width: max(context.width - answerX, 1),
                                semibold: true)
            let arrowHeight = answer.lines.first.map { $0.bottom - $0.top } ?? prose
            build.add(PieceLayout(texts: [], quoteBar: nil, height: arrowHeight, decorations: [
                .symbol(SymbolSlot(name: "arrow.turn.down.right",
                                   rect: CGRect(x: 0, y: 0, width: Metrics.answerIconWidth, height: arrowHeight),
                                   tint: .tertiary, pointSize: prose * 0.85)),
            ]), at: CGPoint(x: x, y: y))
            text(answer, at: CGPoint(x: answerX, y: y))
            build.regions.append(AccessibleRegion(id: "answered-answer-\(tool.id)-\(index)",
                                                  rect: CGRect(x: x, y: y, width: width, height: answer.height),
                                                  text: InlineMarkdown.plainText(entry.answer.answer)))
            y += answer.height
            if let notes = entry.answer.notes {
                next()
                let string = String(localized: "Notes: \(notes)", bundle: .module)
                let layout = plain(string, size: prose, width: width)
                text(layout, at: CGPoint(x: x, y: y))
                build.regions.append(AccessibleRegion(id: "answered-notes-\(tool.id)-\(index)",
                                                      rect: CGRect(x: x, y: y, width: width, height: layout.height),
                                                      text: string))
                y += layout.height
            }
            if let preview = entry.answer.preview {
                next()
                y = self.preview(preview, tool: tool, index: index, x: x, top: y, width: width, context: context,
                                 into: &build)
            }
        }
        let bottom = max(y, inset + tile)
        build.regions.insert(AccessibleRegion(id: "answered-questions-\(tool.id)",
                                              rect: CGRect(x: 0, y: inset, width: context.width, height: bottom - inset),
                                              text: answeredString, kind: .container,
                                              textRect: CGRect(x: x, y: inset, width: width, height: answered.height)),
                             at: 0)
        return build.row(id: tool.id, version: version, context: context, height: bottom + inset)
    }

    /// An entry's Preview toggle (chevron + label, metadata secondary) over its box (`QuestionPreviewBox`), the box on
    /// the fold. Returns the bottom (all open).
    private static func preview(_ preview: String, tool: ToolRow, index: Int, x: Double, top: Double, width: Double,
                                context: TranscriptLayoutContext, into build: inout ToolLayout.Build) -> Double {
        let key = TranscriptRowState.previewKey(tool.id, entry: index)
        let meta = TranscriptType.size(.metadata, bodySize: context.bodySize)
        let chevronSize = TranscriptType.size(.caption2, bodySize: context.bodySize)
        let labelString = String(localized: "Preview", bundle: .module)
        let label = plain(labelString, size: meta, width: width)
        let lineHeight = max(label.height, chevronSize)
        let chevron = CGRect(x: x, y: top + (lineHeight - chevronSize) / 2, width: chevronSize, height: chevronSize)
        let labelX = x + chevronSize + Double(Spacing.xs)
        build.add(PieceLayout(texts: [.init(layout: label, origin: .zero, role: .chrome)], quoteBar: nil, height: label.height),
                  at: CGPoint(x: labelX, y: top + (lineHeight - label.height) / 2))
        let toggle = CGRect(x: x, y: top, width: labelX - x + (label.lines.first?.width ?? 0), height: lineHeight)
        build.regions.append(AccessibleRegion(id: "answered-preview-toggle-\(tool.id)-\(index)", rect: toggle,
                                              text: labelString, kind: .toggle, key: key))
        let foldStart = top + lineHeight
        let boxTop = foldStart + Double(Spacing.xs)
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
                      at: CGPoint(x: x, y: boxTop))
        } else {
            build.add(PieceLayout(texts: [.init(layout: body, origin: CGPoint(x: padding, y: padding), role: .body)],
                                  quoteBar: nil, height: boxHeight), at: CGPoint(x: x, y: boxTop))
        }
        let box = CGRect(x: x, y: boxTop, width: width, height: boxHeight)
        build.backdrops.append(.init(rect: box, radius: 6, kind: .fill(.quaternaryHalf)))
        build.backdrops.append(.init(rect: box, radius: 6, kind: .border(.quaternary)))
        build.regions.append(AccessibleRegion(id: "answered-preview-\(tool.id)-\(index)", rect: box, text: string))
        build.folds.append(Fold(key: key, expandsByDefault: false, start: foldStart, end: box.maxY, toggle: toggle,
                                chevron: chevron))
        return box.maxY
    }

    // MARK: Text

    private static func plain(_ string: String, size: Double, width: Double) -> TextLayout {
        TextLayout(TranscriptText.plain(string, font: TranscriptFonts.system(size: size), role: .secondary), x: 0,
                   width: width, lineSpacing: 0)
    }

    /// `string`'s inline Markdown (`InlineMarkdown`: code chips, emphasis, links) at `size` in `role`.
    private static func inline(_ string: String, size: Double, role: TextRole, width: Double,
                               semibold: Bool = false) -> TextLayout {
        var fonts = TranscriptFonts.make(bodySize: size)
        if semibold {
            let body = TranscriptFonts.semibold(size: size)
            fonts = TranscriptFonts(bodySize: size, body: body, bold: TranscriptFonts.traits(body, .traitBold),
                                    italic: TranscriptFonts.traits(body, .traitItalic),
                                    boldItalic: TranscriptFonts.traits(body, [.traitBold, .traitItalic]), code: fonts.code,
                                    marker: fonts.marker, headings: fonts.headings)
        }
        return TextLayout(TranscriptText.attributed(InlineMarkdown.parse(string), fonts: fonts, role: role), x: 0,
                          width: width, lineSpacing: 0)
    }
}
