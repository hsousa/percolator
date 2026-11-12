import Foundation
import Markdown

/// A Markdown table as `MarkdownTableView` draws it: a plain `Grid` of `Text`, no per-cell geometry readers.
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

extension MarkdownTableModel {
    /// Rows shorter or longer than the header are padded or cut to its width.
    init(_ table: Markdown.Table) {
        let header = Array(table.head.cells.map(Self.cell))
        let width = max(header.count, table.columnAlignments.count)
        func padded(_ cells: [Cell]) -> [Cell] {
            Array((cells + Array(repeating: Cell(text: AttributedString()), count: max(0, width - cells.count))).prefix(width))
        }
        self.header = padded(header)
        rows = table.body.rows.map { padded(Array($0.cells.map(Self.cell))) }
        alignments = (0..<width).map { column -> Alignment in
            switch column < table.columnAlignments.count ? table.columnAlignments[column] : nil {
            case .center: .center
            case .right: .trailing
            case .left, nil: .leading
            }
        }
    }

    /// A cell's inline markup; code spans as the `.code` intent (`MarkdownTableView.styled` draws them).
    private static func cell(_ cell: Markdown.Table.Cell) -> Cell {
        var text = AttributedString()
        for child in cell.children { AgentMarkdown.appendInline(child, codeSpans: .intent, to: &text) }
        return Cell(text: text)
    }
}
