import CoreText
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #737: a reply's code blocks and tables on the layout core (ADR 0014): highlighted unwrapped code, tables sized from
/// their cells' layouts, content wider than the column in a horizontal clip slot.
@Suite(.timeLimit(.minutes(1))) struct CodeTableLayoutTests {
    static let context = TranscriptLayoutContext(width: 700, bodySize: TranscriptType.designBodySize, linkingFiles: false)

    static func reply(_ text: String, context: TranscriptLayoutContext = context, isStreaming: Bool = false,
                      pieces: TranscriptPieceCache = TranscriptPieceCache()) -> RowLayout? {
        TranscriptLayoutBuilder.layout(.text(id: "r", text: text, isStreaming: isStreaming), version: 1, context: context,
                                       pieces: pieces, markdown: MarkdownBlockCache(countLimit: 50))
    }

    static func clips(_ piece: PieceLayout) -> [ClipSlot] {
        piece.decorations.compactMap { if case .clip(let slot) = $0 { slot } else { nil } }
    }

    /// The code's text layout: in the piece, else in its clip slot.
    static func codeText(_ piece: PieceLayout) -> (PieceLayout.PlacedText, inClip: Bool)? {
        if let clip = clips(piece).first, let text = clip.content.texts.first { return (text, true) }
        return piece.texts.last.map { ($0, false) }
    }

    /// A Markdown table laid out on its own, with its column widths.
    static func table(_ markdown: String) throws -> TableLayout.Result {
        let blocks = AgentMarkdown.parse(markdown, imageScheme: nil)
        let model = try #require(blocks.lazy.compactMap { if case .table(let model) = $0 { model } else { nil } }.first)
        return TableLayout.make(model, context: context)
    }

    static func fence(_ code: String, _ language: String = "swift") -> String { "```\(language)\n\(code)\n```" }

    /// The row's pieces drawn in `expansion` (a code block lays out every Wrap / Preview state, #859: the folds pick one).
    static func shown(_ row: RowLayout, _ expansion: Expansion = [:]) -> [RowLayout.PlacedPiece] {
        let geometry = FoldGeometry(folds: row.folds, expansion: row.expansion { expansion[$0] ?? $1 })
        return row.pieces.filter { !geometry.hides(top: $0.origin.y, bottom: $0.origin.y + $0.layout.height) }
    }

    /// A table's shape: what each cell draws where, its height, its column widths.
    static func shape(_ result: TableLayout.Result) -> [String] {
        let texts = result.piece.texts + clips(result.piece).flatMap(\.content.texts)
        return ["\(result.piece.height) \(result.columnWidths)"]
            + texts.map { "\($0.origin) \($0.layout.height) \($0.layout.lines.count)" }
    }

    /// A resize reuses a table's measures and its cells while its columns don't change (#resize): what a shared cache
    /// gives at each width is what a cold layout there gives, columns fitting or squeezed.
    @Test func aCachedTableLaysOutAsACold() throws {
        let markdown = "| Name | Source | Tokens |\n|------|--------|-------:|\n"
            + (0 ..< 6).map { "| `item-\($0)` | **plugin** with a few more words | \($0 * 37) |" }.joined(separator: "\n")
        let blocks = AgentMarkdown.parse(markdown, imageScheme: nil)
        let model = try #require(blocks.lazy.compactMap { if case .table(let model) = $0 { model } else { nil } }.first)
        let shared = TableLayout.Cache()
        for width in [700.0, 650, 600, 300, 260, 700] {
            let context = TranscriptLayoutContext(width: width, bodySize: TranscriptType.designBodySize, linkingFiles: false)
            let cached = TableLayout.make(model, context: context, cache: shared)
            let cold = TableLayout.make(model, context: context, cache: TableLayout.Cache())
            #expect(Self.shape(cached) == Self.shape(cold), "at \(width)")
        }
    }

    // MARK: Column sizing

    /// Columns that fit keep their natural (widest unwrapped cell) widths.
    @Test func columnsThatFitKeepTheirNaturalWidths() {
        #expect(TableLayout.columnWidths(natural: [50, 80], minimum: [20, 30], available: 400) == [50, 80])
    }

    /// Too wide: each column starts at its minimum and the room left goes to them in proportion to what they lack.
    @Test func columnsTooWideShareTheRoomByWhatTheyLack() {
        let widths = TableLayout.columnWidths(natural: [100, 300], minimum: [50, 50], available: 200)
        // 100 to share; lacks 50 and 250 -> +1/6 and +5/6.
        #expect(abs(widths[0] - (50 + 100.0 / 6)) < 0.001)
        #expect(abs(widths[1] - (50 + 500.0 / 6)) < 0.001)
        #expect(abs(widths.reduce(0, +) - 200) < 0.001)
    }

    /// Minimums past the room: the table keeps them (and scrolls); a minimum is never above the natural width.
    @Test func minimumsPastTheRoomAreKept() {
        #expect(TableLayout.columnWidths(natural: [100, 40], minimum: [90, 60], available: 100) == [90, 40])
    }

    // MARK: Tables

    /// A table that fits: cells at their column's x, `columnSpacing` apart inside `padding`, a border hugging the grid,
    /// a separator under each row but the last, the header semibold. No clip.
    @Test func aTableThatFitsHugsItsColumns() throws {
        let markdown = "| Name | Size |\n|---|---|\n| a | 1 |\n| bb | 22 |"
        try #require(Self.reply(markdown)?.pieces.count == 1)
        let result = try Self.table(markdown)
        let table = result.piece
        #expect(Self.clips(table).isEmpty)
        let texts = table.texts
        try #require(texts.count == 6)
        let padding = TableLayout.padding
        let firstColumn = ceil(max(texts[0].layout.lines[0].width, texts[2].layout.lines[0].width, texts[4].layout.lines[0].width))
        #expect(Double(texts[0].origin.x) == padding)
        #expect(Double(texts[1].origin.x) == padding + firstColumn + TableLayout.columnSpacing)
        let widths = result.columnWidths
        let gridWidth = widths.reduce(0, +) + TableLayout.columnSpacing
        let borders = table.decorations.compactMap { if case .border(let rect, _, _) = $0 { rect } else { nil } }
        #expect(borders == [CGRect(x: 0, y: 0, width: gridWidth + 2 * padding, height: table.height)])
        let rules = table.decorations.compactMap { if case .rule(let rect) = $0 { rect } else { nil } }
        #expect(rules.count == 2)
        #expect(rules.allSatisfy { $0.minX == padding && $0.width == gridWidth && $0.height == 1 })
        // Header semibold, rows regular.
        let headerFont = try #require(Self.font(texts[0].layout))
        let bodyFont = try #require(Self.font(texts[2].layout))
        #expect(Self.weight(headerFont) > Self.weight(bodyFont))
    }

    /// Cells of one row share their first baseline; rows are `rowSpacing` from the separator between them.
    @Test func cellsOfARowShareTheirBaseline() throws {
        let row = try #require(Self.reply("| # Big | small |\n|---|---|\n| a | b |"))
        let table = row.pieces[0].layout
        let baselines = table.texts.prefix(2).map { Double($0.origin.y) + $0.layout.lines[0].origin.y }
        #expect(abs(baselines[0] - baselines[1]) < 0.001)
        let rule = try #require(table.decorations.compactMap { if case .rule(let rect) = $0 { rect } else { nil } }.first)
        let headerBottom = table.texts.prefix(2).map { Double($0.origin.y) + $0.layout.height }.max() ?? 0
        #expect(abs(Double(rule.minY) - (headerBottom + TableLayout.rowSpacing)) < 0.001)
        #expect(abs(Double(table.texts[2].origin.y) - (Double(rule.maxY) + TableLayout.rowSpacing)) < 0.001)
    }

    /// A column's alignment places each line by its ink: trailing ends at the column's right edge, centred in the middle.
    @Test func alignedColumnsPlaceLinesByTheirInk() throws {
        let result = try Self.table("| left | right | mid |\n|:---|---:|:---:|\n| a | b | c |\n| longer | longest | middle |")
        let table = result.piece
        let widths = result.columnWidths
        let padding = TableLayout.padding, spacing = TableLayout.columnSpacing
        let b = table.texts[4]
        let bRight = Double(b.origin.x) + b.layout.lines[0].origin.x + b.layout.lines[0].width
        #expect(abs(bRight - (padding + widths[0] + spacing + widths[1])) < 0.5)
        let c = table.texts[5]
        let cMid = Double(c.origin.x) + c.layout.lines[0].origin.x + c.layout.lines[0].width / 2
        #expect(abs(cMid - (padding + widths[0] + widths[1] + 2 * spacing + widths[2] / 2)) < 0.5)
    }

    /// A table whose columns wrap to fit the row: wider than natural would be, no clip, cells wrapped.
    @Test func aTableTooWideWrapsItsCellsBeforeScrolling() throws {
        let long = Array(repeating: "word", count: 60).joined(separator: " ")
        let row = try #require(Self.reply("| A | B |\n|---|---|\n| \(long) | \(long) |"))
        let table = row.pieces[0].layout
        #expect(Self.clips(table).isEmpty)
        let borders = table.decorations.compactMap { if case .border(let rect, _, _) = $0 { rect } else { nil } }
        #expect(borders.first?.width ?? 0 <= 700 + 0.5)
        #expect(table.texts[2].layout.lines.count > 1)
    }

    /// Columns whose minimums don't fit: the table fills the row in a clip slot whose content is the whole grid, its
    /// cells at their minimum widths.
    @Test func aTableWhoseWordsDontFitScrollsInAClip() throws {
        let words = (0..<12).map { "column-\($0)-unbreakable" }
        let header = "| " + words.joined(separator: " | ") + " |"
        let rule = "|" + String(repeating: "---|", count: words.count)
        let row = try #require(Self.reply(header + "\n" + rule + "\n" + header))
        let table = row.pieces[0].layout
        let clip = try #require(Self.clips(table).first)
        #expect(table.texts.isEmpty)
        #expect(clip.contentWidth > clip.rect.width)
        #expect(clip.content.texts.count == 24)
        let borders = table.decorations.compactMap { if case .border(let rect, _, _) = $0 { rect } else { nil } }
        #expect(borders == [CGRect(x: 0, y: 0, width: 700, height: table.height)])
        // Inside the border.
        #expect(clip.rect == CGRect(x: 1, y: 1, width: 698, height: table.height - 2))
        let last = try #require(clip.content.texts.last)
        #expect(Double(last.origin.x) + last.layout.lines[0].width <= clip.contentWidth)
    }

    /// Inline code in a cell is a chip, as in prose.
    @Test func inlineCodeInACellIsAChip() throws {
        let row = try #require(Self.reply("| A |\n|---|\n| `x` |"))
        #expect(row.pieces[0].layout.texts[1].layout.chips.count == 1)
    }

    // MARK: Code blocks

    /// A code block: header strip (logo + label, copy slot trailing), code under it unwrapped at `padding`, a fill and
    /// a border around it all; the row's height is its pieces'.
    @Test func aCodeBlockHasAHeaderAndUnwrappedCode() throws {
        let long = String(repeating: "x", count: 40)
        let row = try #require(Self.reply(Self.fence("let a = 1\nlet b = \"\(long)\"")))
        try #require(Self.shown(row).count == 1)
        let piece = Self.shown(row)[0].layout
        let (code, inClip) = try #require(Self.codeText(piece))
        #expect(!inClip)
        #expect(code.layout.lines.count == 2)
        #expect(Double(code.origin.x) == CodeBlockMetrics.padding)
        #expect(Double(code.origin.y) == CodeBlockMetrics.headerHeight + CodeBlockMetrics.topPadding)
        #expect(piece.height == CodeBlockMetrics.headerHeight + CodeBlockMetrics.topPadding + code.layout.height
            + CodeBlockMetrics.padding)
        let full = CGRect(x: 0, y: 0, width: 700, height: piece.height)
        #expect(piece.decorations.contains(.fill(full, radius: CodeBlockLayout.cornerRadius, .code)))
        #expect(piece.decorations.contains(.border(full, radius: CodeBlockLayout.cornerRadius, .quaternary)))
        let copy = try #require(piece.decorations.compactMap { if case .copyCode(let rect, let code) = $0 { (rect, code) } else { nil } }.first)
        #expect(copy.1 == "let a = 1\nlet b = \"\(long)\"")
        #expect(copy.0.maxX == 700 - CodeBlockMetrics.headerTrailing && copy.0.height == CodeBlockMetrics.headerRow)
        #expect(Double(copy.0.maxY) == CodeBlockMetrics.headerHeight)
        let marks = piece.decorations.compactMap { if case .languageMark(let rect, let mark) = $0 { (rect, mark) } else { nil } }
        #expect(marks.map(\.1) == [.asset("language-swift")])
        // The mark sits as far from the top edge as from the left (#92 header padding).
        let mark = try #require(marks.first?.0)
        #expect(mark.minX == CodeBlockMetrics.padding && mark.minY == CodeBlockMetrics.padding)
        #expect(piece.texts.first?.layout.string.string == "Swift")
        #expect(row.height([:]) == TranscriptRowInsets.replyTop + piece.height + TranscriptRowInsets.standard)
    }

    /// Without a fence tag: no label, no mark; an unknown tag: as written, with the generic symbol.
    @Test func labelsFollowTheFenceTag() throws {
        let bare = try #require(Self.reply("```\nplain\n```")).pieces[0].layout
        #expect(bare.texts.count == 1)
        #expect(!bare.decorations.contains { if case .languageMark = $0 { true } else { false } })
        let cobol = try #require(Self.reply(Self.fence("DISPLAY 'HI'.", "cobol"))).pieces[0].layout
        #expect(cobol.texts.first?.layout.string.string == "cobol")
        #expect(cobol.decorations.contains { if case .languageMark(_, .symbol(Languages.genericSymbol)) = $0 { true } else { false } })
    }

    /// A line wider than the row: the code moves into a clip slot under the header (inside the border) whose content
    /// is as wide as the widest line plus the insets; the line never wraps.
    @Test func codeWiderThanTheRowScrollsInAClip() throws {
        let long = String(repeating: "abcdefghij", count: 20)
        let piece = try #require(Self.reply(Self.fence("short\n\(long)"))).pieces[0].layout
        let clip = try #require(Self.clips(piece).first)
        let (code, inClip) = try #require(Self.codeText(piece))
        #expect(inClip)
        #expect(code.layout.lines.count == 2)
        let widest = code.layout.lines.map(\.width).max() ?? 0
        #expect(abs(clip.contentWidth - (widest + 2 * CodeBlockMetrics.padding - 2)) < 0.001)
        #expect(clip.rect == CGRect(x: 1, y: CodeBlockMetrics.headerHeight, width: 698,
                                    height: piece.height - CodeBlockMetrics.headerHeight - 1))
        #expect(Double(code.origin.x) == CodeBlockMetrics.padding - 1)
        #expect(Double(code.origin.y) == CodeBlockMetrics.topPadding)
    }

    /// Highlight runs map to the glyph ranges of their spans: `let` (0..<3) is a keyword run, the string literal a
    /// string run, the rest the text colour.
    @Test func highlightRunsMapToTheirGlyphRanges() throws {
        let piece = try #require(Self.reply(Self.fence("let a = \"hi\""))).pieces[0].layout
        let (code, _) = try #require(Self.codeText(piece))
        let runs = code.layout.lines.flatMap(\.runs)
        #expect(runs.contains { $0.range == NSRange(location: 0, length: 3) && $0.role == .keyword })
        #expect(runs.contains { $0.range == NSRange(location: 8, length: 4) && $0.role == .string })
        #expect(runs.contains { NSIntersectionRange($0.range, NSRange(location: 3, length: 3)).length > 0 && $0.role == .primary })
    }

    /// Past the highlight limit (or without a language) code is plain: nothing parsed.
    @Test func codePastTheLimitIsPlain() {
        let fonts = TranscriptLayoutContext(width: 700, bodySize: TranscriptType.designBodySize, linkingFiles: false)
        let over = CodeBlockLayout.make(code: "let a = 1", language: "swift", context: fonts, highlightLimit: 5)
        let roles = over.texts.flatMap { $0.layout.lines.flatMap(\.runs).map(\.role) }
        #expect(Set(roles) == [.primary, .secondary])
        let none = CodeBlockLayout.make(code: "let a = 1", language: nil, context: fonts)
        #expect(Set(none.texts.flatMap { $0.layout.lines.flatMap(\.runs).map(\.role) }) == [.primary])
    }

    /// Spans depend on the code, not the width: a block laid out at another width (a resize) isn't parsed again.
    @Test func spansAreParsedOncePerCodeWhateverTheWidth() {
        let spans = CodeSpanCache()
        for width in [700.0, 500.0] {
            let context = TranscriptLayoutContext(width: width, bodySize: TranscriptType.designBodySize, linkingFiles: false)
            _ = CodeBlockLayout.make(code: "let a = 1", language: "swift", context: context, spans: spans)
        }
        #expect(spans.builds == 1)
    }

    /// A streaming reply's last code block is still being written: plain until the reply finishes (no parse per
    /// chunk); a finished block above it is highlighted.
    @Test func aStreamingRepliesOpenCodeBlockIsPlain() throws {
        func roles(_ row: RowLayout, _ index: Int) -> Set<TextRole> {
            Set(row.pieces[index].layout.texts.flatMap { $0.layout.lines.flatMap(\.runs).map(\.role) })
        }
        let text = Self.fence("let a = 1") + "\n\nThen:\n\n```swift\nlet b = 2"
        let streaming = try #require(Self.reply(text, isStreaming: true))
        // Pieces: block 0's scrolling and wrapped variants, the prose, the last block's two variants (#859).
        #expect(roles(streaming, 0).contains(.keyword))
        #expect(!roles(streaming, 3).contains(.keyword))
        let finished = try #require(Self.reply(text + "\n```"))
        #expect(roles(finished, 3).contains(.keyword))
    }

    /// A column's minimum keeps a word with an astral character, and a chip with its padding, whole.
    @Test func longestWordKeepsSurrogatesAndChipsWhole() {
        let font = TranscriptFonts.system(size: 14)
        func width(_ text: String) -> Double {
            Double(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(TranscriptText.plain(text, font: font)), nil, nil, nil))
        }
        #expect(abs(TableLayout.longestWord(TranscriptText.plain("a deploy🚀prod b", font: font)) - width("deploy🚀prod")) < 0.01)
        let chip = "\u{202F}code\u{202F}"
        #expect(abs(TableLayout.longestWord(TranscriptText.plain("a \(chip)", font: font)) - width(chip)) < 0.01)
    }

    /// A chip ending a trailing-aligned cell ends at the column's edge, its padding inside the column.
    @Test func aChipEndingAnAlignedCellStaysInItsColumn() throws {
        let result = try Self.table("| right |\n|---:|\n| `x` |")
        let cell = result.piece.texts[1]
        let chip = try #require(cell.layout.chips.first)
        #expect(Double(cell.origin.x) + Double(chip.maxX) <= TableLayout.padding + result.columnWidths[0] + 0.5)
    }

    // MARK: Rows

    /// Blocks keep their `Spacing.m` gap around code and tables.
    @Test func codeAndTablesStackLikeBlocks() throws {
        let row = try #require(Self.reply("Before\n\n" + Self.fence("x") + "\n\n| A |\n|---|\n| b |\n\nAfter"))
        let shown = Self.shown(row)
        try #require(shown.count == 4)
        let geometry = FoldGeometry(folds: row.folds, expansion: row.expansion { $1 })
        for index in 1..<4 {
            let above = shown[index - 1]
            let aboveTop = geometry.y(above.origin.y)
            #expect(abs(geometry.y(shown[index].origin.y) - (aboveTop + above.layout.height + Double(Spacing.m))) < 0.001)
        }
    }

    /// A reply with code or a table reads as regions: prose text, the code's language label (`code-block-language`)
    /// and code (`code-block`), one per table row (#191); one without keeps a single element.
    @Test func codeAndTableRowsReadAsRegions() throws {
        let row = try #require(Self.reply("Intro\n\n" + Self.fence("print(1)", "py") + "\n\n| A | B |\n|---|---|\n| c | d |"))
        let byID = Dictionary(row.regions.compactMap { region in region.id.map { ($0, region) } }, uniquingKeysWith: { a, _ in a })
        #expect(byID["code-block-language"]?.text == "Python")
        #expect(byID["code-block"]?.text == "print(1)")
        #expect(row.regions.first?.text == "Intro")
        // One element per table row: the header names, then each row's cells under their headers.
        let rows = row.regions.suffix(2)
        #expect(rows.map(\.text) == ["A, B", "A: c, B: d"])
        let table = row.pieces[3]
        let first = try #require(table.layout.texts.first)
        #expect(rows.first?.rect.origin == CGPoint(x: first.origin.x, y: table.origin.y + first.origin.y))
        let code = try #require(byID["code-block"])
        #expect(abs(Double(code.rect.minY) - (Double(row.pieces[1].origin.y) + CodeBlockMetrics.headerHeight)) < 0.001)
        #expect(Self.reply("Just prose")?.regions.map(\.text) == ["Just prose"], "prose alone reads per block too (#741)")
    }

    /// A table row reads only its non-empty cells (a cell under an empty header bare); an empty row reads nothing (#191).
    /// Each row's element spans its cells, the tallest wrapped one included.
    @Test func tableRowsSkipEmptyCellsAndEmptyRows() throws {
        let tall = String(repeating: "wrapping words ", count: 40)
        let markdown = "| A | |\n|---|---|\n| x | y |\n| | |\n| | z |\n| `code` | \(tall) |"
        let row = try #require(Self.reply(markdown))
        let tallText = tall.trimmingCharacters(in: .whitespaces)
        try #require(row.regions.map(\.text) == ["A", "A: x, y", "z", "A: code, \(tallText)"])
        let texts = row.pieces[0].layout.texts, top = row.pieces[0].origin.y
        try #require(texts.count == 10)
        // Row-major cells, two per row: each row's element holds both of its cells' text, top to bottom.
        for (region, cells) in zip(row.regions, [[0, 1], [2, 3], [6, 7], [8, 9]]) {
            let bounds = region.rect.insetBy(dx: -0.001, dy: -0.001)
            for index in cells {
                let cell = texts[index]
                let corner = CGPoint(x: cell.origin.x, y: top + cell.origin.y)
                #expect(bounds.contains(corner), "\(region.text) misses cell \(index)")
                #expect(bounds.contains(CGPoint(x: corner.x, y: corner.y + cell.layout.height - 0.01)),
                        "\(region.text) cuts cell \(index)")
            }
        }
        #expect(row.regions[3].rect.height >= texts[9].layout.height)
    }

    /// A table too wide for the row reads per row too, each at its unscrolled place in the clip (#191).
    @Test func aWideTableReadsPerRowAtItsUnscrolledPlace() throws {
        let words = (0..<12).map { "column-\($0)-unbreakable" }
        let header = "| " + words.joined(separator: " | ") + " |"
        let rule = "|" + String(repeating: "---|", count: words.count)
        let row = try #require(Self.reply(header + "\n" + rule + "\n" + header))
        let clip = try #require(Self.clips(row.pieces[0].layout).first)
        try #require(row.regions.count == 2)
        #expect(row.regions[0].text == words.joined(separator: ", "))
        #expect(row.regions[1].text == words.map { "\($0): \($0)" }.joined(separator: ", "))
        let first = try #require(clip.content.texts.first)
        #expect(row.regions[0].rect.origin == CGPoint(x: clip.rect.minX + first.origin.x,
                                                      y: row.pieces[0].origin.y + clip.rect.minY + first.origin.y))
        #expect(row.regions[0].rect.width > clip.rect.width)
    }

    /// Clipped content still reads as the row's text; a file image beside code reads as its name.
    @Test func clippedCodeAndImagesReadInTheRowsText() throws {
        let long = String(repeating: "abcdefghij", count: 20)
        let wide = try #require(Self.reply(Self.fence(long)))
        #expect(RowLayout.text(of: wide.pieces).contains(long))
        let linking = TranscriptLayoutContext(width: 700, bodySize: TranscriptType.designBodySize, linkingFiles: true)
        let row = try #require(Self.reply(Self.fence("x") + "\n\n![shot](/tmp/a.png)", context: linking))
        #expect(row.regions.last?.text == "shot")
        #expect(row.regions.last.map { Double($0.rect.height) } == InlineImageMetrics.thumbnailHeight)
    }

    /// A streamed reply lays out a finished code block once: the next chunk reuses its piece.
    @Test func aFinishedCodeBlockIsLaidOutOnce() throws {
        let pieces = TranscriptPieceCache()
        let start = "Intro\n\n" + Self.fence("let a = 1") + "\n\nMore"
        _ = try #require(Self.reply(start, isStreaming: true, pieces: pieces))
        let builds = pieces.builds
        _ = try #require(Self.reply(start + " text", isStreaming: true, pieces: pieces))
        // Only the changed paragraph.
        #expect(pieces.builds == builds + 1)
    }

    // MARK: Helpers

    static func font(_ layout: TextLayout) -> CTFont? {
        layout.string.attribute(TranscriptText.fontKey, at: 0, effectiveRange: nil) as! CTFont?  // swiftlint:disable:this force_cast
    }

    static func weight(_ font: CTFont) -> Double {
        let traits = CTFontCopyTraits(font) as NSDictionary
        return (traits[kCTFontWeightTrait] as? Double) ?? 0
    }
}
