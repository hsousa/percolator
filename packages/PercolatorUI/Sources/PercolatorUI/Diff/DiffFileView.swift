#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
import PercolatorProtocol
import SwiftUI

/// One file's unified diff: hunk headers, a two-column line-number gutter, a `+`/`−` marker (never colour alone), highlighted
/// text and word-level emphasis. A solid content surface (no glass).
public struct DiffFileView: View {
    let file: DiffFile
    /// Highlighted lines by row id, valid only for the hash they were built from.
    @State private var highlighted: (hash: String, lines: [String: AttributedString])?
    /// The scroll view's width: the rows are at least this wide, so a line's background spans the pane.
    @State private var viewportWidth: CGFloat = 0

    public init(file: DiffFile) {
        self.file = file
    }

    public var body: some View {
        let rows = DiffPresentation.rows(for: file)
        let width = Self.gutterWidth(for: file)
        Group {
            if file.isBinary {
                DiffUnavailable(title: "Binary File", symbol: "doc.zipper", description: Text("There's no text diff for this file.", bundle: .module))
            } else if file.tooLarge {
                DiffUnavailable(
                    title: "Diff Too Large",
                    symbol: "doc.text.magnifyingglass",
                    description: Text("Open the file in an editor to review it.", bundle: .module)
                )
            } else if rows.isEmpty {
                DiffUnavailable(title: "No Text Changes", symbol: "equal.circle")
            } else {
                // A lazy stack in a horizontal scroll view has no width of its own (it would size to whichever rows are
                // materialised and wrap the rest into that), so it gets an explicit one: the widest line, or the pane.
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { row in rowView(row, gutterWidth: width) }
                    }
                    .frame(width: max(viewportWidth, Self.contentWidth(for: rows, gutterWidth: width)), alignment: .leading)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { viewportWidth = $0 }
            }
        }
        .background(.background)
        .task(id: file.hash) { await highlight(rows) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("diff-file-view")
    }

    @ViewBuilder
    private func rowView(_ row: DiffPresentation.Row, gutterWidth: CGFloat) -> some View {
        switch row.kind {
        case .hunkHeader(let header):
            Text(verbatim: header)
                .font(.callout.monospaced())
                .fixedSize(horizontal: true, vertical: false)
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
                text(for: line, id: row.id, emphasis: emphasis).fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
            }
            .font(.callout.monospaced())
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
        var styled = highlighted.flatMap { $0.hash == file.hash ? $0.lines[id] : nil } ?? AttributedString(line.text.isEmpty ? " " : line.text)
        if let emphasis, let range = Self.range(of: emphasis, in: styled) {
            styled[range].backgroundColor = (line.kind == .added ? Color.diffAdded : Color.diffRemoved).opacity(0.35)
        }
        return Text(styled)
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

    /// The width the widest row needs: its text at the monospaced callout advance (`DiffPresentation.columns`), plus the
    /// gutter, marker, spacing and padding around it.
    static func contentWidth(for rows: [DiffPresentation.Row], gutterWidth: CGFloat) -> CGFloat {
        var lineColumns = 0
        var headerColumns = 0
        for row in rows {
            switch row.kind {
            case .hunkHeader(let header): headerColumns = max(headerColumns, DiffPresentation.columns(header))
            case .line(let line, _): lineColumns = max(lineColumns, DiffPresentation.columns(line.text))
            }
        }
        let advance = codeAdvance
        let chrome = Spacing.m * 2 + gutterWidth * 2 + 12 + Spacing.s * 3
        return ceil(max(CGFloat(lineColumns) * advance + chrome, CGFloat(headerColumns) * advance + Spacing.m * 2)) + 1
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
