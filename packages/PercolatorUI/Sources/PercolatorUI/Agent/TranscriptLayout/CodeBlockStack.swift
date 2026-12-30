import CoreGraphics
import Foundation

/// Which laid-out state of a code block a piece is (#859): unwrapped and scrolling, wrapped at the row width, or the
/// Markdown preview's frame around `contentHeight` of prose.
enum CodeBlockVariant: Hashable, Sendable {
    case scroll
    case wrapped
    case preview(contentHeight: Double)
}

/// Every state of one code block laid out at once (#859), as tool expansion is: one variant per state stacked at
/// all-open positions, each a band of `Fold`s on the block's `CodeBlockOptions` keys, so a toggle lays nothing out.
///
/// - Source, scrolling: collapsed while Wrap is on (or Preview).
/// - Source, wrapped: collapsed while Wrap is off (or Preview).
/// - Preview (Markdown fences): collapsed while Preview is off.
///
/// Each variant's header buttons are the toggles of its folds (a click lands on the one band that shows).
enum CodeBlockStack {
    struct Result {
        var pieces: [RowLayout.PlacedPiece] = []
        var folds: [Fold] = []
        var regions: [AccessibleRegion] = []
        var height = 0.0
    }

    /// A piece through the row's cache: its source, the width it is laid out at (the cache key's), how to make it.
    typealias Cached = (TranscriptPieceCache.Source, Double, () -> PieceLayout) -> PieceLayout

    static func make(code: String, language: String?, row: String, block: Int, top: Double,
                     context: TranscriptLayoutContext, highlights: Bool, cached: Cached) -> Result {
        let wrapKey = CodeBlockOptions.key(row: row, block: block, .wrap)
        let previewKey = CodeBlockOptions.key(row: row, block: block, .preview)
        let wrapDefault = CodeBlockOptions.wrapsByDefault(language: language)
        let offersPreview = CodeBlockOptions.offersPreview(language: language)
        var result = Result()
        var y = top

        func source(_ variant: CodeBlockVariant) -> TranscriptPieceCache.Source {
            .code(code, language: language, highlighted: highlights, variant: variant)
        }
        func fold(_ key: String, _ expandsByDefault: Bool, inverted: Bool, _ band: ClosedRange<Double>, toggle: CGRect?) {
            guard let toggle else { return }
            result.folds.append(Fold(key: key, expandsByDefault: expandsByDefault, start: band.lowerBound,
                                     end: band.upperBound, toggle: toggle, inverted: inverted))
        }
        func regions(_ piece: PieceLayout, controls: CodeBlockLayout.Controls, at y: Double) {
            let rects = CodeBlockLayout.buttonRects(width: context.width, controls: controls)
            if let label = CodeBlockLayout.labelRect(in: piece), let text = piece.texts.first?.layout.string.string {
                result.regions.append(AccessibleRegion(id: "code-block-language", rect: label.offsetBy(dx: 0, dy: y), text: text))
            }
            if let wrap = rects.wrap {
                result.regions.append(AccessibleRegion(id: "code-block-wrap", rect: wrap.offsetBy(dx: 0, dy: y),
                                                       text: String(localized: "Wrap", bundle: .module), kind: .toggle,
                                                       key: wrapKey, onOff: true))
            }
            if let preview = rects.preview {
                result.regions.append(AccessibleRegion(id: "code-block-preview", rect: preview.offsetBy(dx: 0, dy: y),
                                                       text: String(localized: "Preview", bundle: .module), kind: .toggle,
                                                       key: previewKey, onOff: true))
            }
        }

        // Source: scrolling, then wrapped.
        for wrapped in [false, true] {
            let controls = CodeBlockLayout.Controls(wrap: wrapped, offersPreview: offersPreview)
            let piece = cached(source(wrapped ? .wrapped : .scroll), context.width) {
                CodeBlockLayout.make(code: code, language: language, context: context, highlights: highlights,
                                     controls: controls)
            }
            result.pieces.append(.init(layout: piece, origin: CGPoint(x: 0, y: y), quoteBarAbove: 0))
            let band = y...(y + piece.height)
            let rects = CodeBlockLayout.buttonRects(width: context.width, controls: controls)
            fold(wrapKey, wrapDefault, inverted: !wrapped, band, toggle: rects.wrap?.offsetBy(dx: 0, dy: y))
            if offersPreview { fold(previewKey, false, inverted: true, band, toggle: rects.preview?.offsetBy(dx: 0, dy: y)) }
            regions(piece, controls: controls, at: y)
            result.regions.append(AccessibleRegion(id: "code-block",
                                                   rect: CodeBlockLayout.codeRect(in: piece).offsetBy(dx: 0, dy: y), text: code))
            y = band.upperBound
        }
        if offersPreview {
            let controls = CodeBlockLayout.Controls(wrap: false, previewing: true, offersPreview: true)
            let content = previewContent(code, context: context, cached: cached)
            let frame = cached(source(.preview(contentHeight: content.height)), context.width) {
                CodeBlockLayout.frame(code: code, language: language, context: context, contentHeight: content.height,
                                      controls: controls)
            }
            let inset = CodeBlockMetrics.padding
            let contentTop = y + CodeBlockMetrics.headerHeight + CodeBlockMetrics.topPadding
            result.pieces.append(.init(layout: frame, origin: CGPoint(x: 0, y: y), quoteBarAbove: 0))
            regions(frame, controls: controls, at: y)
            for placed in content.pieces {
                let moved = placed.offsetBy(CGPoint(x: inset, y: contentTop))
                result.pieces.append(moved)
                result.regions.append(AccessibleRegion(
                    id: nil, rect: CGRect(x: moved.origin.x, y: moved.origin.y, width: context.width - 2 * inset,
                                          height: moved.layout.height),
                    text: RowLayout.text(of: [moved])))
            }
            let band = y...(y + frame.height)
            let rects = CodeBlockLayout.buttonRects(width: context.width, controls: controls)
            fold(previewKey, false, inverted: false, band, toggle: rects.preview?.offsetBy(dx: 0, dy: y))
            y = band.upperBound
        }
        result.height = y - top
        return result
    }

    /// The block's content read as transcript prose, inside its insets: prose rows and tables as a reply lays them out,
    /// nested code as plain mono text, a rule as a rule, an image as its name. Pieces relative to the content's top-left.
    static func previewContent(_ code: String, context: TranscriptLayoutContext, cached: Cached)
        -> (pieces: [RowLayout.PlacedPiece], height: Double) {
        var inner = context
        inner.width = max(context.width - 2 * CodeBlockMetrics.padding, 1)
        var pieces: [RowLayout.PlacedPiece] = []
        var y = 0.0
        func place(_ piece: PieceLayout, quoteBarAbove: Double = 0) {
            pieces.append(.init(layout: piece, origin: CGPoint(x: 0, y: y), quoteBarAbove: quoteBarAbove))
            y += piece.height
        }
        func textPiece(_ string: NSAttributedString) -> PieceLayout {
            let text = TextLayout(string, x: 0, width: inner.width, lineSpacing: CodeBlockMetrics.lineSpacing)
            return PieceLayout(texts: [.init(layout: text, origin: .zero, role: .body)], quoteBar: nil, height: text.height)
        }
        for (index, block) in AgentMarkdown.parse(code, imageScheme: nil).enumerated() {
            if index > 0 { y += Double(Spacing.m) }
            switch block {
            case .prose(let rows):
                for rowIndex in rows.indices {
                    let space = ProseRows.space(above: rowIndex, in: rows, bodySize: inner.bodySize)
                    y += space
                    place(cached(.prose(rows[rowIndex]), inner.width) { ProsePieceLayout.make(rows[rowIndex], context: inner) },
                          quoteBarAbove: ProseRows.barJoinsAbove(rowIndex, in: rows) ? space : 0)
                }
            case .code(let source, _):
                let font = TranscriptFonts.monospaced(size: TranscriptType.codeSize(bodySize: inner.bodySize))
                place(textPiece(TranscriptText.plain(source.isEmpty ? " " : source, font: font, role: .code)))
            case .table(let table):
                place(cached(.table(table), inner.width) { TableLayout.make(table, context: inner).piece })
            case .rule:
                place(PieceLayout(texts: [], quoteBar: nil, height: TranscriptLayoutBuilder.ruleThickness,
                                  decorations: [.rule(CGRect(x: 0, y: 0, width: inner.width,
                                                             height: TranscriptLayoutBuilder.ruleThickness))]))
            // Only a panel's text has them.
            case .remoteImage: break
            case .image(let path, let caption):
                let fonts = TranscriptFontsCache.fonts(bodySize: inner.bodySize)
                place(textPiece(TranscriptText.plain(InlineImageSlot.name(path: path, caption: caption), font: fonts.body,
                                                     role: .secondary)))
            }
        }
        return (pieces, y)
    }
}
