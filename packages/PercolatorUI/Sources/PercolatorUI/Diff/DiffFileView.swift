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
///
/// Cost: a card is built whole as it nears the screen, so its views must not grow with its lines. Unwrapped, the gutter
/// and the code are ONE `Text` each at an exact line height, and the line backgrounds one `Canvas` behind them (a view
/// per line stalled fast scrolling for a frame or more per card); wrapped, lines differ in height, so each is a row of a
/// lazy stack.
public struct DiffFileView: View {
    let file: DiffFile
    let wrapLines: Bool
    /// Highlighted lines by row id, valid only for the hash they were built from.
    @State private var highlighted: (hash: String, lines: [String: AttributedString])?

    public init(file: DiffFile, wrapLines: Bool = false) {
        self.file = file
        self.wrapLines = wrapLines
    }

    public var body: some View {
        let rows = DiffPresentation.rows(for: file)
        let digits = Self.digits(for: file)
        let styled = highlighted.flatMap { $0.hash == file.hash ? $0.lines : nil }
        Group {
            if rows.isEmpty {
                Text("No text changes.", bundle: .module)
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(Spacing.m)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if wrapLines {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in wrappedRow(row, digits: digits, styled: styled) }
                }
            } else {
                unwrapped(rows, digits: digits, styled: styled)
            }
        }
        .font(.callout.monospaced())
        .background(.background)
        .task(id: file.hash) { await highlight(rows) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("diff-card-body-\(file.path)")
    }

    // MARK: Unwrapped: one gutter text, one code text, the backgrounds drawn behind

    private func unwrapped(_ rows: [DiffPresentation.Row], digits: Int, styled: [String: AttributedString]?) -> some View {
        let height = Self.lineHeight
        return HStack(alignment: .top, spacing: 0) {
            Text(verbatim: Self.gutter(rows, digits: digits))
                .foregroundStyle(.tertiary)
                .lineHeight(.exact(points: height))
                .fixedSize()
                .padding(.leading, Spacing.m)
                .padding(.trailing, Spacing.s)
            ScrollView(.horizontal) {
                Text(Self.code(rows, styled: styled))
                    .lineHeight(.exact(points: height))
                    .fixedSize()
                    .padding(.trailing, Spacing.m)
            }
        }
        .background { DiffLineBackgrounds(kinds: rows.map(\.background)) }
    }

    /// The gutter column: each row's old and new numbers right-aligned in `digits` columns and its marker; a hunk header's
    /// row is blank.
    nonisolated static func gutter(_ rows: [DiffPresentation.Row], digits: Int) -> String {
        rows.map { row in
            switch row.kind {
            case .hunkHeader: " "
            case .line(let line, _): gutterLine(line, digits: digits)
            }
        }
        .joined(separator: "\n")
    }

    nonisolated static func gutterLine(_ line: DiffHunkLine, digits: Int) -> String {
        func number(_ value: Int?) -> String {
            let text = value.map(String.init) ?? ""
            return String(repeating: " ", count: max(0, digits - text.count)) + text
        }
        return "\(number(line.oldNumber)) \(number(line.newNumber)) \(marker(line.kind))"
    }

    /// The code column: each row's text (highlighted when `styled` has it, with its emphasis), a hunk header in the
    /// secondary colour; one line per row.
    nonisolated static func code(_ rows: [DiffPresentation.Row], styled: [String: AttributedString]?) -> AttributedString {
        var result = AttributedString()
        for (index, row) in rows.enumerated() {
            if index > 0 { result.append(AttributedString("\n")) }
            switch row.kind {
            case .hunkHeader(let header):
                var text = lineText(nil, plain: header)
                text.foregroundColor = .secondary
                result.append(text)
            case .line(let line, let emphasis):
                result.append(text(for: line, styled: styled?[row.id], emphasis: emphasis))
            }
        }
        return result
    }

    // MARK: Wrapped: one row per line

    @ViewBuilder
    private func wrappedRow(_ row: DiffPresentation.Row, digits: Int, styled: [String: AttributedString]?) -> some View {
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
                Text(verbatim: Self.gutterLine(line, digits: digits)).foregroundStyle(.tertiary)
                Text(Self.text(for: line, styled: styled?[row.id], emphasis: emphasis))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, Spacing.m)
            .background(Self.background(line.kind))
        }
    }

    // MARK: Shared

    nonisolated private static func text(for line: DiffHunkLine, styled: AttributedString?, emphasis: Range<Int>?) -> AttributedString {
        var text = lineText(styled, plain: line.text)
        if let emphasis, let range = range(of: emphasis, in: text) {
            text[range].backgroundColor = (line.kind == .added ? Color.diffAdded : Color.diffRemoved).opacity(0.35)
        }
        return text
    }

    /// A line's text, highlighted when available. An empty line is a space, highlighted or not: an empty line in the wrapped
    /// rows' `Text` is shorter than a line.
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
        // Tagged with the hash the rows came from: if the file moved on meanwhile, the body ignores this result.
        highlighted = (hash, result)
    }

    nonisolated static func marker(_ kind: DiffHunkLine.Kind) -> String {
        switch kind {
        case .added: "+"
        case .removed: "−"
        case .context: " "
        }
    }

    fileprivate static func background(_ kind: DiffHunkLine.Kind) -> Color {
        switch kind {
        case .added: .diffAdded.opacity(0.18)
        case .removed: .diffRemoved.opacity(0.18)
        case .context: .clear
        }
    }

    /// Digits of a line-number column wide enough for the file's largest number (at least two).
    private static func digits(for file: DiffFile) -> Int {
        let largest = file.hunks.lazy.flatMap(\.lines).map { max($0.oldNumber ?? 0, $0.newNumber ?? 0) }.max() ?? 0
        return max(String(largest).count, 2)
    }

    /// A line-number column wide enough for `largestNumber` (at least two digits). Shared with the Files preview.
    static func gutterWidth(largestNumber: Int) -> CGFloat {
        CGFloat(max(String(largestNumber).count, 2)) * 8 + 4
    }

    #if canImport(AppKit)
    private static var codeFont: NSFont {
        NSFont.monospacedSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular)
    }
    #else
    private static var codeFont: UIFont {
        UIFont.monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular)
    }
    #endif

    /// One column of `.callout.monospaced()`.
    static var codeAdvance: CGFloat {
        ("0" as NSString).size(withAttributes: [.font: codeFont]).width
    }

    /// One line of `.callout.monospaced()`, rounded up to a whole point: every row of the unwrapped columns is this tall,
    /// so gutter, code and backgrounds stay row for row (a fallback font in a line can't make it taller).
    static var lineHeight: CGFloat {
        let font = codeFont
        return ceil(font.ascender - font.descender + font.leading)
    }

    /// An `AttributedString` range for a UTF-16 offset range, nil when it doesn't fit the string.
    nonisolated private static func range(of offsets: Range<Int>, in text: AttributedString) -> Range<AttributedString.Index>? {
        let utf16 = String(text.characters).utf16
        guard offsets.upperBound <= utf16.count,
              let lower = utf16.index(utf16.startIndex, offsetBy: offsets.lowerBound, limitedBy: utf16.endIndex),
              let upper = utf16.index(utf16.startIndex, offsetBy: offsets.upperBound, limitedBy: utf16.endIndex),
              let from = AttributedString.Index(lower, within: text), let to = AttributedString.Index(upper, within: text) else { return nil }
        return from ..< to
    }
}

extension DiffPresentation.Row {
    /// What fills the row's band behind both unwrapped columns.
    fileprivate var background: DiffLineBackgrounds.Kind {
        switch kind {
        case .hunkHeader: .hunkHeader
        case .line(let line, _): .line(line.kind)
        }
    }
}

/// The unwrapped rows' backgrounds, one band per row of equal height (the columns' exact line height), in one `Canvas`.
struct DiffLineBackgrounds: View {
    enum Kind: Equatable {
        case hunkHeader
        case line(DiffHunkLine.Kind)
    }

    let kinds: [Kind]

    var body: some View {
        Canvas { context, size in
            guard !kinds.isEmpty else { return }
            let height = size.height / CGFloat(kinds.count)
            for (index, kind) in kinds.enumerated() {
                let band = Path(CGRect(x: 0, y: CGFloat(index) * height, width: size.width, height: height))
                switch kind {
                case .hunkHeader: context.fill(band, with: .style(.quaternary.opacity(0.4)))
                case .line(.context): continue
                case .line(let line): context.fill(band, with: .color(DiffFileView.background(line)))
                }
            }
        }
    }
}
