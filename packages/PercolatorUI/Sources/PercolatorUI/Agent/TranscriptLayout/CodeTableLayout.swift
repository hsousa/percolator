import CoreGraphics
import CoreText
import Foundation
import Synchronization

/// A fenced code block (#737, `HighlightedCodeBlock`'s look): a header strip (language mark and label, the Wrap and
/// Preview toggles when `controls` is set, Copy trailing) over the code in code mono (`TranscriptType.codeSize`),
/// highlighted for its language (tree-sitter spans as `TextRole.syntax` runs, laid out off main with the row),
/// `CodeBlockMetrics` insets, on a `SyntaxPalette.fill` with a border. Unwrapped code wider than the row moves into a
/// `ClipSlot` under the header: the cell scrolls it sideways. Wrapped (#859) it breaks at the row width. `stack` lays
/// out every state of a block (`CodeBlockStack`).
enum CodeBlockLayout {
    static let cornerRadius = 10.0

    /// The header toggles of one laid-out state (#859).
    struct Controls: Hashable, Sendable {
        /// Laid out wrapped; the Wrap button reads on.
        var wrap = false
        /// The Markdown preview is showing (Source reads on); no Wrap then.
        var previewing = false
        /// Markdown fences: Preview / Source is offered.
        var offersPreview = false

        var showsWrap: Bool { !previewing }
    }

    /// The header buttons' rects (block-relative), Wrap, Preview, then Copy trailing, each a header-row square.
    static func buttonRects(width: Double, controls: Controls?) -> (copy: CGRect, preview: CGRect?, wrap: CGRect?) {
        let header = CodeBlockMetrics.headerRow
        let copy = CGRect(x: width - CodeBlockMetrics.headerTrailing - header, y: CodeBlockMetrics.headerInset,
                          width: header, height: header)
        guard let controls else { return (copy, nil, nil) }
        let preview = controls.offersPreview ? copy.offsetBy(dx: -header, dy: 0) : nil
        let wrap = controls.showsWrap ? (preview ?? copy).offsetBy(dx: -header, dy: 0) : nil
        return (copy, preview, wrap)
    }

    /// The Wrap button's symbol; Preview's reads Source (a code glyph) while previewing.
    static let wrapSymbol = "arrow.turn.down.left"
    static func previewSymbol(previewing: Bool) -> String {
        previewing ? "chevron.left.forwardslash.chevron.right" : "eye"
    }

    /// The header strip's texts and chrome: the language mark and label, the toggles, Copy.
    private static func header(code: String, language: String?, context: TranscriptLayoutContext,
                               controls: Controls?) -> (texts: [PieceLayout.PlacedText], chrome: [PieceLayout.Decoration]) {
        let padding = CodeBlockMetrics.padding
        let row = CodeBlockMetrics.headerRow, top = CodeBlockMetrics.headerInset
        var texts: [PieceLayout.PlacedText] = []
        var chrome: [PieceLayout.Decoration] = []
        var labelX = padding
        if let mark = Languages.mark(for: language) {
            let size = Double(CodeLanguageMark.size)
            chrome.append(.languageMark(CGRect(x: padding, y: top + (row - size) / 2, width: size, height: size), mark))
            labelX += size + Double(Spacing.xs)
        }
        let rects = buttonRects(width: context.width, controls: controls)
        let leftmost = rects.wrap ?? rects.preview ?? rects.copy
        if let label = Languages.label(for: language) {
            let font = TranscriptFonts.system(size: TranscriptType.size(.callout, bodySize: context.bodySize))
            let layout = TextLayout(TranscriptText.plain(label, font: font, role: .secondary), x: 0,
                                    width: max(leftmost.minX - Double(Spacing.s) - labelX, 1), lineSpacing: 0, maxLines: 1)
            texts.append(.init(layout: layout, origin: CGPoint(x: labelX, y: top + (row - layout.height) / 2), role: .chrome))
        }
        let pointSize = TranscriptType.size(.callout, bodySize: context.bodySize)
        if let controls {
            if let wrap = rects.wrap {
                chrome.append(.symbol(SymbolSlot(name: wrapSymbol, rect: wrap, tint: controls.wrap ? .accent : .secondary,
                                                 pointSize: pointSize)))
            }
            if let preview = rects.preview {
                chrome.append(.symbol(SymbolSlot(name: previewSymbol(previewing: controls.previewing), rect: preview,
                                                 tint: controls.previewing ? .accent : .secondary, pointSize: pointSize)))
            }
        }
        chrome.append(.copyCode(rects.copy, code: code))
        return (texts, chrome)
    }

    static func make(code: String, language: String?, context: TranscriptLayoutContext,
                     highlightLimit: Int = HighlightedText.maxHighlightedLength, highlights: Bool = true,
                     spans spanCache: CodeSpanCache = .shared, controls: Controls? = nil) -> PieceLayout {
        let width = context.width
        let padding = CodeBlockMetrics.padding
        let header = CodeBlockMetrics.headerHeight
        var (texts, chrome) = Self.header(code: code, language: language, context: context, controls: controls)
        let font = TranscriptFonts.monospaced(size: TranscriptType.codeSize(bodySize: context.bodySize))
        let spans = highlights && language != nil && code.utf16.count <= highlightLimit
            ? spanCache.spans(code, language: language) : []
        let wraps = controls?.wrap == true
        let text = TextLayout(DiffLayout.attributed(code.isEmpty ? " " : code, spans: spans, font: font), x: 0,
                              width: wraps ? max(width - 2 * padding, 1) : .greatestFiniteMagnitude,
                              lineSpacing: CodeBlockMetrics.lineSpacing)
        let height = header + CodeBlockMetrics.topPadding + text.height + padding
        let full = CGRect(x: 0, y: 0, width: width, height: height)
        var decorations: [PieceLayout.Decoration] = [.fill(full, radius: cornerRadius, .code)] + chrome
        let contentWidth = (text.lines.map(\.width).max() ?? 0) + 2 * padding
        if contentWidth > width + 0.5 && !wraps {
            // Inside the 1 pt border: the clip view covers what it frames.
            let frame = CGRect(x: 1, y: header, width: width - 2, height: height - header - 1)
            let content = PieceLayout(texts: [.init(layout: text, origin: CGPoint(x: padding - 1, y: CodeBlockMetrics.topPadding),
                                                    role: .body)],
                                      quoteBar: nil, height: frame.height)
            decorations.append(.clip(ClipSlot(rect: frame, contentWidth: contentWidth - 2, content: content)))
        } else {
            texts.append(.init(layout: text, origin: CGPoint(x: padding, y: header + CodeBlockMetrics.topPadding), role: .body))
        }
        decorations.append(.border(full, radius: cornerRadius, .quaternary))
        return PieceLayout(texts: texts, quoteBar: nil, height: height, decorations: decorations)
    }

    /// A block's frame with nothing but its header inside (the Markdown preview's: its content is placed pieces over
    /// the `contentHeight` it leaves).
    static func frame(code: String, language: String?, context: TranscriptLayoutContext, contentHeight: Double,
                      controls: Controls) -> PieceLayout {
        let header = CodeBlockMetrics.headerHeight
        let parts = Self.header(code: code, language: language, context: context, controls: controls)
        let height = header + CodeBlockMetrics.topPadding + contentHeight + CodeBlockMetrics.padding
        let full = CGRect(x: 0, y: 0, width: context.width, height: height)
        let decorations: [PieceLayout.Decoration] = [.fill(full, radius: cornerRadius, .code)] + parts.chrome
            + [.border(full, radius: cornerRadius, .quaternary)]
        return PieceLayout(texts: parts.texts, quoteBar: nil, height: height, decorations: decorations)
    }

    /// Where the code reads in a block laid out by `make` (under the header, across it).
    static func codeRect(in piece: PieceLayout) -> CGRect {
        let header = CodeBlockMetrics.headerHeight
        return CGRect(x: 0, y: header, width: piece.decorations.lazy.compactMap { decoration -> Double? in
            if case .fill(let rect, _, _) = decoration { Double(rect.width) } else { nil }
        }.first ?? 0, height: piece.height - header)
    }

    /// The language label's rect in a block laid out by `make`; nil: no label.
    static func labelRect(in piece: PieceLayout) -> CGRect? {
        guard let label = piece.texts.first, label.origin.y < CodeBlockMetrics.headerHeight else { return nil }
        return CGRect(x: label.origin.x, y: label.origin.y, width: label.layout.lines.first?.width ?? 0,
                      height: label.layout.height)
    }
}

/// Highlight spans per (code, language) (#737): they don't depend on the width, so a block laid out again at another
/// width (a resize) parses nothing. Bounded: emptied once it holds `limit` entries.
final class CodeSpanCache: Sendable {
    static let shared = CodeSpanCache()

    private struct Key: Hashable {
        let code: String
        let language: String?
    }

    private struct State {
        var spans: [Key: [HighlightSpan]] = [:]
        var builds = 0
    }

    private let state = Mutex(State())
    private let limit: Int

    init(limit: Int = 256) { self.limit = limit }

    /// Parses so far.
    var builds: Int { state.withLock { $0.builds } }

    /// `code`'s spans, parsed on a miss (outside the lock: two builders may both parse one block).
    func spans(_ code: String, language: String?) -> [HighlightSpan] {
        let key = Key(code: code, language: language)
        if let hit = state.withLock({ $0.spans[key] }) { return hit }
        let spans = HighlightedText.highlighter.spans(for: code, language: language)
        state.withLock { state in
            if state.spans.count >= limit { state.spans.removeAll() }
            state.spans[key] = spans
            state.builds += 1
        }
        return spans
    }
}

/// A Markdown table (#737, `MarkdownTableView`'s look): cells from their own layouts, header semibold, rows on their
/// first baseline `rowSpacing` from a separator, columns `columnSpacing` apart inside `padding` and a rounded border.
/// Columns size like an HTML auto table: natural (widest unwrapped cell) widths when they fit, else each from its
/// minimum (its longest word, at most `maxWordWidth`) plus a share of the room left by what it lacks; minimums past the
/// row keep their widths and the grid scrolls sideways in a `ClipSlot` filling the row.
enum TableLayout {
    static let padding = Double(Spacing.l)
    static let columnSpacing = Double(Spacing.xl)
    static let rowSpacing = Double(Spacing.m)
    static let cornerRadius = Double(Spacing.l)
    /// A column's minimum never asks for more: a longer word wraps inside it.
    static let maxWordWidth = 160.0

    struct Result {
        let piece: PieceLayout
        let columnWidths: [Double]
    }

    /// A table's column measures (width-independent): natural (widest unwrapped cell) and minimum per column.
    struct Measure: Sendable {
        let natural: [Double]
        let minimum: [Double]
    }

    /// A table's cells laid out at one set of column widths: what a resize reuses while the columns don't change (they
    /// fit naturally, or are all at their minimums), only the frame around them depending on the row's width.
    struct Grid: Sendable {
        let texts: [PieceLayout.PlacedText]
        let rules: [CGRect]
        let height: Double
        let gridWidth: Double
    }

    /// Measures by (table, body size) and settled grids by (table, body size, column widths), shared by every builder
    /// (a resize step lays out a table's row again at each width; its cells only when its columns change). Bounded:
    /// past `capacity` entries a map starts over.
    final class Cache: Sendable {
        static let shared = Cache()
        static let capacity = 256

        private struct GridKey: Hashable {
            let table: MarkdownTableModel
            let bodySize: Double
            let widths: [Double]
        }

        private struct MeasureKey: Hashable {
            let table: MarkdownTableModel
            let bodySize: Double
        }

        private let measures = Mutex([MeasureKey: Measure]())
        private let grids = Mutex([GridKey: Grid]())

        func measure(_ table: MarkdownTableModel, bodySize: Double, make: () -> Measure) -> Measure {
            let key = MeasureKey(table: table, bodySize: bodySize)
            if let hit = measures.withLock({ $0[key] }) { return hit }
            let made = make()
            measures.withLock { map in
                if map.count >= Self.capacity { map.removeAll() }
                map[key] = made
            }
            return made
        }

        func grid(_ table: MarkdownTableModel, bodySize: Double, widths: [Double], make: () -> Grid) -> Grid {
            let key = GridKey(table: table, bodySize: bodySize, widths: widths)
            if let hit = grids.withLock({ $0[key] }) { return hit }
            let made = make()
            grids.withLock { map in
                if map.count >= Self.capacity { map.removeAll() }
                map[key] = made
            }
            return made
        }
    }

    static func make(_ table: MarkdownTableModel, context: TranscriptLayoutContext, cache: Cache = .shared) -> Result {
        let fonts = TranscriptFontsCache.fonts(bodySize: context.bodySize)
        func strings() -> [[NSAttributedString]] {
            [table.header.map { string($0, fonts: fonts, header: true) }]
                + table.rows.map { $0.map { string($0, fonts: fonts, header: false) } }
        }
        let columns = table.header.count
        let measure = cache.measure(table, bodySize: context.bodySize) {
            var natural = [Double](repeating: 0, count: columns)
            var minimum = [Double](repeating: 0, count: columns)
            for row in strings() {
                for (column, cell) in row.enumerated() where column < columns {
                    natural[column] = max(natural[column], ceil(naturalWidth(cell)))
                    minimum[column] = max(minimum[column], ceil(min(longestWord(cell), maxWordWidth)))
                }
            }
            return Measure(natural: natural, minimum: minimum)
        }
        let spacing = columnSpacing * Double(max(columns - 1, 0))
        let widths = columnWidths(natural: measure.natural, minimum: measure.minimum,
                                  available: context.width - 2 * padding - spacing)
        // Only widths a resize keeps across steps (all natural, or all at their minimums) are worth keeping: squeezed
        // columns share the room left, so each width gets its own, never asked again.
        let settled = widths == measure.natural || widths == measure.minimum
        let make = { grid(table, strings(), widths: widths, spacing: spacing, bodySize: context.bodySize) }
        let grid = settled ? cache.grid(table, bodySize: context.bodySize, widths: widths, make: make) : make()
        let texts = grid.texts, rules = grid.rules, height = grid.height, gridWidth = grid.gridWidth
        let tableWidth = gridWidth + 2 * padding
        guard tableWidth > context.width + 0.5 else {
            let border = PieceLayout.Decoration.border(CGRect(x: 0, y: 0, width: tableWidth, height: height),
                                                       radius: cornerRadius, .quaternary)
            return Result(piece: PieceLayout(texts: texts, quoteBar: nil, height: height,
                                             decorations: rules.map(PieceLayout.Decoration.rule) + [border]),
                          columnWidths: widths)
        }
        // Inside the 1 pt border, the content shifted to match.
        let frame = CGRect(x: 1, y: 1, width: context.width - 2, height: height - 2)
        let shifted = texts.map { PieceLayout.PlacedText(layout: $0.layout, origin: CGPoint(x: $0.origin.x - 1, y: $0.origin.y - 1),
                                                         role: $0.role) }
        let shiftedRules = rules.map { PieceLayout.Decoration.rule($0.offsetBy(dx: -1, dy: -1)) }
        let clip = ClipSlot(rect: frame, contentWidth: tableWidth - 2,
                            content: PieceLayout(texts: shifted, quoteBar: nil, height: frame.height, decorations: shiftedRules))
        let border = PieceLayout.Decoration.border(CGRect(x: 0, y: 0, width: context.width, height: height),
                                                   radius: cornerRadius, .quaternary)
        return Result(piece: PieceLayout(texts: [], quoteBar: nil, height: height, decorations: [.clip(clip), border]),
                      columnWidths: widths)
    }

    /// The cells of `all` (header first) laid out in columns `widths` wide, first-baseline rows, rules between them.
    private static func grid(_ table: MarkdownTableModel, _ all: [[NSAttributedString]], widths: [Double], spacing: Double,
                             bodySize: Double) -> Grid {
        let columns = table.header.count
        let gridWidth = widths.reduce(0, +) + spacing
        var texts: [PieceLayout.PlacedText] = []
        var rules: [CGRect] = []
        let lineSpacing = TranscriptType.lineSpacing(bodySize: bodySize)
        var y = padding
        for (index, row) in all.enumerated() {
            if index > 0 {
                y += rowSpacing
                rules.append(CGRect(x: padding, y: y, width: gridWidth, height: TranscriptLayoutBuilder.ruleThickness))
                y += TranscriptLayoutBuilder.ruleThickness + rowSpacing
            }
            let layouts = row.prefix(columns).enumerated().map { column, cell in
                TextLayout(cell, x: 0, width: widths[column], lineSpacing: lineSpacing,
                           alignment: table.alignments[column].factor)
            }
            let ascent = layouts.map { $0.lines.first?.ascent ?? 0 }.max() ?? 0
            var x = padding
            var bottom = y
            for (column, layout) in layouts.enumerated() {
                let top = y + ascent - (layout.lines.first?.ascent ?? 0)
                texts.append(.init(layout: layout, origin: CGPoint(x: x, y: top), role: .body))
                bottom = max(bottom, top + layout.height)
                x += widths[column] + columnSpacing
            }
            y = bottom
        }
        return Grid(texts: texts, rules: rules, height: y + padding, gridWidth: gridWidth)
    }

    /// Column widths for `available` points: `natural` when they fit; else each column's minimum (never above its
    /// natural width) plus the room left shared by what each lacks of its natural width; the minimums when they don't
    /// fit either.
    static func columnWidths(natural: [Double], minimum: [Double], available: Double) -> [Double] {
        guard natural.reduce(0, +) > available else { return natural }
        let floors = zip(natural, minimum).map { min($0, $1) }
        let room = available - floors.reduce(0, +)
        guard room > 0 else { return floors }
        let lacking = zip(natural, floors).map { $0 - $1 }
        let total = lacking.reduce(0, +)
        guard total > 0 else { return floors }
        return zip(floors, lacking).map { $0 + room * $1 / total }
    }

    /// One text element per table row (#191; one per cell made a `/context` answer hundreds of elements), piece-relative,
    /// spanning the row's cells: the header reads its names ("A, B"), a body row its cells under their headers
    /// ("A: c, B: d"). Empty cells are left out (under an empty header a cell reads bare), an empty row reads nothing. A
    /// wide table's rows sit where they are unscrolled in its clip.
    static func rowRegions(in piece: PieceLayout, table: MarkdownTableModel) -> [AccessibleRegion] {
        let clip = piece.decorations.lazy.compactMap { if case .clip(let slot) = $0 { slot } else { nil } }.first
        let texts = clip?.content.texts ?? piece.texts
        let offset = clip.map { CGPoint(x: $0.rect.minX, y: $0.rect.minY) } ?? .zero
        let columns = table.header.count
        guard columns > 0 else { return [] }
        let headers = table.header.map(\.plainText)
        let spoken = [headers.filter { !$0.isEmpty }.joined(separator: ", ")] + table.rows.map { cells in
            zip(headers, cells.map(\.plainText)).compactMap { header, cell in
                cell.isEmpty ? nil : header.isEmpty ? cell : "\(header): \(cell)"
            }.joined(separator: ", ")
        }
        return spoken.enumerated().compactMap { index, text in
            let cells = texts.dropFirst(index * columns).prefix(columns)
            guard !text.isEmpty, let first = cells.first else { return nil }
            let top = cells.map { Double($0.origin.y) }.min() ?? 0
            let bottom = cells.map { Double($0.origin.y) + $0.layout.height }.max() ?? 0
            let trailing = cells.map { Double($0.origin.x) + ($0.layout.lines.map { $0.origin.x + $0.width }.max() ?? 0) }
                .max() ?? 0
            return AccessibleRegion(id: nil, rect: CGRect(x: first.origin.x + offset.x, y: top + offset.y,
                                                          width: trailing - first.origin.x, height: bottom - top),
                                    text: text)
        }
    }

    /// A cell's string: its inline markup as prose (code spans as chips), the header semibold.
    static func string(_ cell: MarkdownTableModel.Cell, fonts: TranscriptFonts, header: Bool) -> NSAttributedString {
        let string = NSMutableAttributedString(attributedString: TranscriptText.attributed(chips(cell.text), fonts: fonts))
        guard header else { return string }
        let semibold = TranscriptFonts.semibold(size: fonts.bodySize)
        string.enumerateAttribute(TranscriptText.fontKey, in: NSRange(location: 0, length: string.length)) { value, range, _ in
            guard let value else { return }
            let font = value as! CTFont  // swiftlint:disable:this force_cast
            let traits = CTFontGetSymbolicTraits(font)
            // Code keeps its mono, bold its weight; regular and italic text turn semibold.
            guard !traits.contains(.traitMonoSpace), !traits.contains(.traitBold) else { return }
            let header = traits.contains(.traitItalic) ? TranscriptFonts.traits(semibold, .traitItalic) : semibold
            string.addAttribute(TranscriptText.fontKey, value: header, range: range)
        }
        return string
    }

    /// A cell's code spans (the `.code` intent) as prose chips: padded with narrow no-break spaces, tagged `InlineCodeKey`.
    static func chips(_ text: AttributedString) -> AttributedString {
        var out = AttributedString()
        for run in text.runs {
            guard var intent = run.inlinePresentationIntent, intent.contains(.code) else {
                out += text[run.range]
                continue
            }
            intent.remove(.code)
            var chip = AttributedString(AgentMarkdown.chipPad + String(text[run.range].characters) + AgentMarkdown.chipPad)
            chip[InlineCodeKey.self] = true
            if !intent.isEmpty { chip.inlinePresentationIntent = intent }
            if let link = run.link { chip.link = link }
            out += chip
        }
        return out
    }

    private static func naturalWidth(_ string: NSAttributedString) -> Double {
        TextLayout(string, x: 0, width: .greatestFiniteMagnitude, lineSpacing: 0).lines.map(\.width).max() ?? 0
    }

    /// The widest run of non-whitespace (by scalar: an astral character is one; a chip's no-break-space padding belongs to
    /// it): narrower, the column would break inside a word.
    static func longestWord(_ string: NSAttributedString) -> Double {
        var widest = 0.0
        var start: Int?
        var offset = 0
        func close(at end: Int) {
            guard let from = start else { return }
            let line = CTLineCreateWithAttributedString(string.attributedSubstring(from: NSRange(location: from, length: end - from)))
            widest = max(widest, CTLineGetTypographicBounds(line, nil, nil, nil))
            start = nil
        }
        for scalar in string.string.unicodeScalars {
            if scalar.properties.isWhitespace && scalar != "\u{202F}" {
                close(at: offset)
            } else if start == nil {
                start = offset
            }
            offset += scalar.utf16.count
        }
        close(at: offset)
        return widest
    }
}

extension MarkdownTableModel.Alignment {
    /// Where a line sits in its column (`TextLayout`'s alignment).
    var factor: Double {
        switch self {
        case .leading: 0
        case .center: 0.5
        case .trailing: 1
        }
    }
}
