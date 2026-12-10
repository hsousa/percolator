import SwiftUI

/// A markdown table as a plain `Grid` of `Text`: no per-cell geometry readers or preferences, so it costs nothing to
/// scroll past. Header row semibold, rows separated by dividers, inside a rounded border.
struct MarkdownTableView: View {
    let table: MarkdownTableModel

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Spacing.xl, verticalSpacing: Spacing.m) {
            GridRow {
                ForEach(table.header.indices, id: \.self) { column in
                    cell(table.header[column], column: column)
                        .fontWeight(.semibold)
                        .gridColumnAlignment(table.alignments[column].horizontal)
                }
            }
            ForEach(table.rows.indices, id: \.self) { row in
                Divider()
                GridRow {
                    ForEach(table.rows[row].indices, id: \.self) { column in cell(table.rows[row][column], column: column) }
                }
            }
        }
        .padding(Spacing.l)
        .overlay {
            RoundedRectangle(cornerRadius: Spacing.l, style: .continuous).strokeBorder(.quaternary)
        }
    }

    private func cell(_ cell: MarkdownTableModel.Cell, column: Int) -> some View {
        let text = Self.styled(cell.text)
        // Fixed vertically: a cell placed in a row shorter than its wrapped text would truncate it (a preview's table
        // showed two lines per cell until laid out again).
        return AgentMarkdown.text(text).multilineTextAlignment(table.alignments[column].text)
            .fixedSize(horizontal: false, vertical: true)
            .linkHover(text)
    }

    /// `Text` doesn't draw the code intent itself: inline code is monospaced and neutral like prose chips. A cell's code
    /// carries no `InlineCodeKey`, so its `ProseRenderer` (link bounds, `linkHover`) draws no chip: a plain background
    /// stands in for it.
    static func styled(_ text: AttributedString) -> AttributedString {
        var text = text
        for (intent, range) in text.runs[\.inlinePresentationIntent] where intent?.contains(.code) == true {
            text[range].font = .body.monospaced()
            text[range].foregroundColor = .primary
            text[range].backgroundColor = .primary.opacity(ChipRects.opacity)
        }
        return text
    }
}

extension MarkdownTableModel.Alignment {
    var horizontal: HorizontalAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    var text: TextAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}
