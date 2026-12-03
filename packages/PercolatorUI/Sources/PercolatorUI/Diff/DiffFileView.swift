#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
import PercolatorProtocol
import SwiftUI

/// One file's unified diff inside its card (#1152): hunk headers, a two-column line-number gutter, a `+`/`−` marker (never
/// colour alone), highlighted text and word-level emphasis. Unwrapped, the gutter stays put while the code scrolls
/// sideways on its own (the outer view keeps the vertical wheel: `DiffWheelRouter`); wrapped, nothing scrolls sideways.
/// A solid content surface (no glass).
public struct DiffFileView: View {
    let file: DiffFile
    let wrapLines: Bool
    /// Highlighted lines by row id, valid only for the hash they were built from.
    @State private var highlighted: (hash: String, lines: [String: AttributedString])?
    /// The code column's visible width: rows are at least this wide, so a line's background spans the card.
    @State private var viewportWidth: CGFloat = 0

    public init(file: DiffFile, wrapLines: Bool = false) {
        self.file = file
        self.wrapLines = wrapLines
    }

    public var body: some View {
        let rows = DiffPresentation.rows(for: file)
        let width = Self.gutterWidth(for: file)
        Group {
            if rows.isEmpty {
                Text("No text changes.", bundle: .module)
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(Spacing.m)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if wrapLines {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in wrappedRow(row, gutterWidth: width) }
                }
            } else {
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { row in gutterRow(row, gutterWidth: width) }
                    }
                    .fixedSize()
                    ScrollView(.horizontal) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(rows) { row in codeRow(row) }
                        }
                        .frame(minWidth: viewportWidth, alignment: .leading)
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { viewportWidth = $0 }
                }
            }
        }
        .font(.callout.monospaced())
        .background(.background)
        .task(id: file.hash) { await highlight(rows) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("diff-card-body-\(file.path)")
    }

    // MARK: Unwrapped: gutter and code side by side, row for row

    @ViewBuilder
    private func gutterRow(_ row: DiffPresentation.Row, gutterWidth: CGFloat) -> some View {
        switch row.kind {
        case .hunkHeader:
            Text(verbatim: " ")
                .padding(.vertical, Spacing.xs)
                .frame(width: gutterChrome(gutterWidth), alignment: .leading)
                .background(.quaternary.opacity(0.4))
        case .line(let line, _):
            HStack(spacing: Spacing.s) {
                number(line.oldNumber, width: gutterWidth)
                number(line.newNumber, width: gutterWidth)
                Text(verbatim: Self.marker(line.kind)).foregroundStyle(.secondary).frame(width: 12)
            }
            .lineLimit(1)
            .padding(.leading, Spacing.m)
            .frame(width: gutterChrome(gutterWidth), alignment: .leading)
            .background(Self.background(line.kind))
        }
    }

    @ViewBuilder
    private func codeRow(_ row: DiffPresentation.Row) -> some View {
        switch row.kind {
        case .hunkHeader(let header):
            Text(verbatim: header)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(.secondary)
                .padding(.vertical, Spacing.xs)
                .padding(.trailing, Spacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.4))
        case .line(let line, let emphasis):
            text(for: line, id: row.id, emphasis: emphasis)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.trailing, Spacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Self.background(line.kind))
        }
    }

    /// The gutter's width: both number columns, the marker, the spacing between and the leading padding.
    private func gutterChrome(_ gutterWidth: CGFloat) -> CGFloat {
        Spacing.m + gutterWidth * 2 + 12 + Spacing.s * 3
    }

    // MARK: Wrapped: one column

    @ViewBuilder
    private func wrappedRow(_ row: DiffPresentation.Row, gutterWidth: CGFloat) -> some View {
        switch row.kind {
        case .hunkHeader(let header):
            Text(verbatim: header)
                .foregroundStyle(.secondary)
                .padding(.horizontal, Spacing.m)
                .padding(.vertical, Spacing.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.4))
        case .line(let line, let emphasis):
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                number(line.oldNumber, width: gutterWidth)
                number(line.newNumber, width: gutterWidth)
                Text(verbatim: Self.marker(line.kind)).foregroundStyle(.secondary).frame(width: 12)
                text(for: line, id: row.id, emphasis: emphasis).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Spacing.m)
            .background(Self.background(line.kind))
        }
    }

    private func number(_ value: Int?, width: CGFloat) -> some View {
        Text(verbatim: value.map(String.init) ?? "")
            .monospacedDigit()
            .foregroundStyle(.tertiary)
            .frame(width: width, alignment: .trailing)
    }

    private func text(for line: DiffHunkLine, id: String, emphasis: Range<Int>?) -> Text {
        var styled = Self.lineText(highlighted.flatMap { $0.hash == file.hash ? $0.lines[id] : nil }, plain: line.text)
        if let emphasis, let range = Self.range(of: emphasis, in: styled) {
            styled[range].backgroundColor = (line.kind == .added ? Color.diffAdded : Color.diffRemoved).opacity(0.35)
        }
        return Text(styled)
    }

    /// A line's text, highlighted when available. An empty line is a space, highlighted or not: `Text("")` is shorter than
    /// a line, and the unwrapped code column must keep the gutter's row height or every blank line shifts it up.
    nonisolated static func lineText(_ highlighted: AttributedString?, plain: String) -> AttributedString {
        let text = highlighted ?? AttributedString(plain)
        return text.characters.isEmpty ? AttributedString(" ") : text
    }

    private func highlight(_ rows: [DiffPresentation.Row]) async {
        guard let language = DiffPresentation.language(forPath: file.path), rows.count <= 4_000 else { highlighted = nil; return }
        let hash = file.hash
        let result: [String: AttributedString]? = await HighlightedText.cancellable {
            var styled: [String: AttributedString] = [:]
            for row in rows {
                guard case .line(let line, _) = row.kind else { continue }
                styled[row.id] = HighlightedText.attributed(line.text, spans: HighlightedText.highlighter.spans(for: line.text, language: language))
            }
            return styled
        }
        guard !Task.isCancelled, let result else { return }
        // Tagged with the hash the rows came from: if the file moved on meanwhile, `text(for:)` ignores this result.
        highlighted = (hash, result)
    }

    nonisolated static func marker(_ kind: DiffHunkLine.Kind) -> String {
        switch kind {
        case .added: "+"
        case .removed: "−"
        case .context: " "
        }
    }

    private static func background(_ kind: DiffHunkLine.Kind) -> Color {
        switch kind {
        case .added: .diffAdded.opacity(0.18)
        case .removed: .diffRemoved.opacity(0.18)
        case .context: .clear
        }
    }

    /// The width of a line-number column wide enough for the file's largest number.
    private static func gutterWidth(for file: DiffFile) -> CGFloat {
        gutterWidth(largestNumber: file.hunks.flatMap(\.lines).compactMap { max($0.oldNumber ?? 0, $0.newNumber ?? 0) }.max() ?? 0)
    }

    /// A line-number column wide enough for `largestNumber` (at least two digits). Shared with the Files preview.
    static func gutterWidth(largestNumber: Int) -> CGFloat {
        CGFloat(max(String(largestNumber).count, 2)) * 8 + 4
    }

    /// One column of `.callout.monospaced()`.
    static var codeAdvance: CGFloat {
        #if canImport(AppKit)
        let font = NSFont.monospacedSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular)
        #else
        let font = UIFont.monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular)
        #endif
        return ("0" as NSString).size(withAttributes: [.font: font]).width
    }

    /// An `AttributedString` range for a UTF-16 offset range, nil when it doesn't fit the string.
    private static func range(of offsets: Range<Int>, in text: AttributedString) -> Range<AttributedString.Index>? {
        let utf16 = String(text.characters).utf16
        guard offsets.upperBound <= utf16.count,
              let lower = utf16.index(utf16.startIndex, offsetBy: offsets.lowerBound, limitedBy: utf16.endIndex),
              let upper = utf16.index(utf16.startIndex, offsetBy: offsets.upperBound, limitedBy: utf16.endIndex),
              let from = AttributedString.Index(lower, within: text), let to = AttributedString.Index(upper, within: text) else { return nil }
        return from ..< to
    }
}
