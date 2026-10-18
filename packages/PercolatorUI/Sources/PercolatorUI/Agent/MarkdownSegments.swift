import Foundation
import Markdown

/// A finished assistant message's markdown, with its top-level tables lifted out so `MarkdownBlock` can draw them as a
/// plain `Grid` of `Text`. MarkdownView's own tables measure every cell with a `GeometryReader` and re-sync style
/// preferences each layout pass, which makes scrolling past a table-heavy message (Claude's `/context`) slow.
enum MarkdownSegment: Equatable, Sendable {
    case markdown(String)
    case table(MarkdownTableModel)
}

struct MarkdownTableModel: Equatable, Sendable {
    enum Alignment: Equatable, Sendable { case leading, center, trailing }

    struct Cell: Equatable, Sendable {
        var text: AttributedString
        var plainText: String { String(text.characters) }
    }

    var header: [Cell]
    /// Every row has `header.count` cells.
    var rows: [[Cell]]
    var alignments: [Alignment]
}

enum MarkdownSegments {
    /// Splits `text` around its top-level tables; text without any comes back whole as one `.markdown` segment.
    /// Everything that isn't a top-level table stays markdown source (by whole lines), for MarkdownView to render.
    static func split(_ text: String) -> [MarkdownSegment] {
        guard text.contains("|") else { return [.markdown(text)] }
        // cmark counts "\r\n" and a lone "\r" as line ends, but "\r\n" is one Character to `split`: normalise first so the
        // table ranges and `lines` agree.
        let text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let document = Document(parsing: text)
        let tables = document.children.compactMap { child -> (lines: ClosedRange<Int>, model: MarkdownTableModel)? in
            guard let table = child as? Markdown.Table, let range = table.range else { return nil }
            return (range.lowerBound.line...max(range.lowerBound.line, range.upperBound.line), model(of: table))
        }
        guard !tables.isEmpty else { return [.markdown(text)] }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var segments: [MarkdownSegment] = []
        var next = 1  // 1-based, like `SourceLocation.line`
        func appendMarkdown(upTo end: Int) {
            // Clamped, so a line count that disagrees with the parser's drops text instead of trapping.
            let lower = min(next - 1, lines.count)
            guard lower < end - 1 else { return }
            var slice = lines[lower..<min(end - 1, lines.count)]
            while let first = slice.first, first.allSatisfy(\.isWhitespace) { slice.removeFirst() }
            while let last = slice.last, last.allSatisfy(\.isWhitespace) { slice.removeLast() }
            if !slice.isEmpty { segments.append(.markdown(slice.joined(separator: "\n"))) }
        }
        for table in tables {
            appendMarkdown(upTo: table.lines.lowerBound)
            segments.append(.table(table.model))
            next = table.lines.upperBound + 1
        }
        appendMarkdown(upTo: lines.count + 1)
        return segments
    }

    private static func model(of table: Markdown.Table) -> MarkdownTableModel {
        let header = Array(table.head.cells.map(cell))
        let width = max(header.count, table.columnAlignments.count)
        func padded(_ cells: [MarkdownTableModel.Cell]) -> [MarkdownTableModel.Cell] {
            Array((cells + Array(repeating: MarkdownTableModel.Cell(text: AttributedString()), count: max(0, width - cells.count))).prefix(width))
        }
        let alignments = (0..<width).map { column -> MarkdownTableModel.Alignment in
            switch column < table.columnAlignments.count ? table.columnAlignments[column] : nil {
            case .center: .center
            case .right: .trailing
            case .left, nil: .leading
            }
        }
        return MarkdownTableModel(
            header: padded(header), rows: table.body.rows.map { padded(Array($0.cells.map(cell))) }, alignments: alignments
        )
    }

    private static func cell(_ cell: Markdown.Table.Cell) -> MarkdownTableModel.Cell {
        var text = AttributedString()
        for child in cell.children { append(child, intent: [], link: nil, to: &text) }
        return MarkdownTableModel.Cell(text: text)
    }

    /// Inline markup as attributes SwiftUI `Text` draws: emphasis, code and strikethrough as presentation intents, links as links.
    private static func append(_ markup: any Markup, intent: InlinePresentationIntent, link: URL?, to text: inout AttributedString) {
        func run(_ string: String, _ intent: InlinePresentationIntent) {
            var run = AttributedString(string)
            if !intent.isEmpty { run.inlinePresentationIntent = intent }
            if let link { run.link = link }
            text += run
        }
        switch markup {
        case let leaf as Markdown.Text: run(leaf.string, intent)
        case let code as InlineCode: run(code.code, intent.union(.code))
        case is SoftBreak: run(" ", intent)
        case is LineBreak: run("\n", intent)
        case let html as InlineHTML: run(html.rawHTML, intent)
        case let image as Markdown.Image:
            for child in image.children { append(child, intent: intent, link: link, to: &text) }
        default:
            var intent = intent
            var link = link
            switch markup {
            case is Emphasis: intent.insert(.emphasized)
            case is Strong: intent.insert(.stronglyEmphasized)
            case is Strikethrough: intent.insert(.strikethrough)
            case let anchor as Markdown.Link: link = anchor.destination.flatMap(URL.init(string:)) ?? link
            default: break
            }
            for child in markup.children { append(child, intent: intent, link: link, to: &text) }
        }
    }
}
