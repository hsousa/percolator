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
/// Cost: a lazy card is built whole as it nears the screen, so what it builds must not grow with its lines. Unwrapped,
/// only the blocks of lines near the visible part exist (`DiffCodeColumns`, #1653); wrapped, lines differ in height, so
/// each is a row of a lazy stack.
public struct DiffFileView: View {
    let file: DiffFile
    let wrapLines: Bool
    /// Highlighted lines by row id, valid only for the hash they were built from.
    @State private var highlighted: (hash: String, lines: [String: AttributedString])?
    /// Read so a new text size (iOS) measures the code's width again.
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(file: DiffFile, wrapLines: Bool = false) {
        self.file = file
        self.wrapLines = wrapLines
    }

    public var body: some View {
        _ = typeSize
        let rows = DiffPresentation.rows(for: file)
        let digits = Self.digits(for: file)
        let styled = highlighted.flatMap { $0.hash == file.hash ? $0.lines : nil }
        return Group {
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
                DiffCodeColumns(
                    rows: rows, digits: digits, codeWidth: Self.codeWidth(rows), styled: styled,
                    version: "\(file.hash)|\(styled != nil)")
            }
        }
        .font(.callout.monospaced())
        .background(.background)
        .task(id: file.hash) { await highlight(rows) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("diff-card-body-\(file.path)")
    }

    // MARK: Unwrapped: a block's gutter and code text (`DiffCodeColumns`)

    /// The gutter column: each row's old and new numbers right-aligned in `digits` columns and its marker; a hunk header's
    /// row is blank.
    nonisolated static func gutter(_ rows: some Collection<DiffPresentation.Row>, digits: Int) -> String {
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
    nonisolated static func code(_ rows: some Collection<DiffPresentation.Row>, styled: [String: AttributedString]?) -> AttributedString {
        var result = AttributedString()
        for (index, row) in rows.enumerated() {
            if index > 0 { result.append(AttributedString("\n")) }
            switch row.kind {
            case .hunkHeader(let header):
                var text = lineText(nil, plain: header)
                text.foregroundColor = .secondary
                result.append(oneLine(text))
            case .line(let line, let emphasis):
                result.append(oneLine(text(for: line, styled: styled?[row.id], emphasis: emphasis)))
            }
        }
        return result
    }

    /// `text` drawn as one line whatever is in it: `Text` starts a new line at a form feed or a CRLF file's `\r`, and at a
    /// tab past its 12th default stop, and the rows below would draw over the next block's.
    nonisolated private static func oneLine(_ text: AttributedString) -> AttributedString {
        guard text.unicodeScalars.contains(where: { $0 == "\t" || lineBreaks.contains($0) }) else { return text }
        var result = AttributedString()
        var column = 0
        for run in text.runs {
            result.append(AttributedString(oneLine(String(text[run.range].characters), column: &column), attributes: run.attributes))
        }
        return result
    }

    /// `text` from `column` on: a tab as spaces up to the next 4-column stop (as `DiffPresentation.columns` counts it), a line
    /// break as one space.
    nonisolated static func oneLine(_ text: String, column: inout Int) -> String {
        var result = ""
        for character in text {
            let drawn: String
            if character == "\t" {
                drawn = String(repeating: " ", count: 4 - column % 4)
            } else if character.unicodeScalars.contains(where: lineBreaks.contains) {
                drawn = " "
            } else {
                drawn = String(character)
            }
            result += drawn
            column += DiffPresentation.columns(drawn)
        }
        return result
    }

    /// What `Text` breaks a line at, besides the newline between rows.
    nonisolated private static let lineBreaks: Set<Unicode.Scalar> = ["\r", "\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}"]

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

    nonisolated static func marker(_ kind: DiffHunkLine.Kind) -> String { DiffMarks.mark(.init(kind)) }

    nonisolated static func background(_ kind: DiffHunkLine.Kind) -> Color { DiffMarks.wash(.init(kind)) }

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

    /// How wide the longest row draws. Never less: the code column has this fixed width, and what is past it can't be
    /// scrolled to. ASCII is counted; anything else may draw in another font, so it is measured.
    static func codeWidth(_ rows: [DiffPresentation.Row]) -> CGFloat {
        let font = codeFont
        var columns = 0
        var widest: CGFloat = 0
        for row in rows {
            let text = switch row.kind {
            case .hunkHeader(let header): header
            case .line(let line, _): line.text
            }
            if text.utf8.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) {
                columns = max(columns, text.utf8.count)
            } else {
                var end = 0
                let drawn = oneLine(text, column: &end)
                if drawn.utf8.allSatisfy({ $0 < 0x80 }) {
                    columns = max(columns, end)
                } else {
                    widest = max(widest, (drawn as NSString).size(withAttributes: [.font: font]).width)
                }
            }
        }
        return ceil(max(widest, CGFloat(columns) * codeAdvance))
    }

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
    var background: DiffLineBackgrounds.Kind {
        switch kind {
        case .hunkHeader: .hunkHeader
        case .line(let line, _): .line(line.kind)
        }
    }
}

/// A block of unwrapped rows' backgrounds, one band per row of equal height (the columns' exact line height), in one `Canvas`.
struct DiffLineBackgrounds: View {
    enum Kind: Equatable {
        case hunkHeader
        case line(DiffHunkLine.Kind)
    }

    let kinds: [Kind]
    /// The columns' exact line height, never a share of the space: an always-shown scroll bar under the code adds to that.
    let lineHeight: CGFloat

    var body: some View {
        Canvas { context, size in
            for (index, kind) in kinds.enumerated() {
                let band = Path(CGRect(x: 0, y: CGFloat(index) * lineHeight, width: size.width, height: lineHeight))
                switch kind {
                case .hunkHeader: context.fill(band, with: .style(.quaternary.opacity(0.4)))
                case .line(.context): continue
                case .line(let line): context.fill(band, with: .color(DiffFileView.background(line)))
                }
            }
        }
    }
}
