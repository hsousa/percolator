import PercolatorProtocol
import SwiftUI

/// Which blocks of an unwrapped file's lines are built (#1653). Every line has one exact height, so where a block sits
/// and how tall the file is are known without building any. Pure.
enum DiffLineBlocks {
    /// Lines in a block, the unit built and drawn at once.
    static let lines = 16
    /// How far past the visible part blocks are built, in points: a scrolled frame rarely meets a missing one.
    static let margin: CGFloat = 240

    static func count(rows: Int) -> Int { (rows + lines - 1) / lines }

    /// The rows of block `index`.
    static func rows(of index: Int, count: Int) -> Range<Int> {
        min(index * lines, count) ..< min((index + 1) * lines, count)
    }

    /// The blocks to build for `visible` (the scroll view's bounds in the file's own coordinates); nil (no scroll view
    /// around it): all of them.
    static func near(_ visible: CGRect?, rows: Int, lineHeight: CGFloat) -> Range<Int> {
        let count = count(rows: rows)
        guard let visible else { return 0 ..< count }
        let height = lineHeight * CGFloat(lines)
        let first = ((visible.minY - margin) / height).rounded(.down)
        let end = ((visible.maxY + margin) / height).rounded(.up)
        let lower = Int(min(max(first, 0), CGFloat(count)))
        return lower ..< max(lower, Int(min(max(end, 0), CGFloat(count))))
    }
}

/// Tests read which blocks a file last built.
@MainActor final class DiffBlockProbe {
    var shown = 0 ..< 0
}

extension EnvironmentValues {
    @Entry var diffBlockProbe: DiffBlockProbe?
}

/// An unwrapped file's lines: the gutter, the code scrolling sideways beside it, the line backgrounds behind both. Only
/// the blocks near the visible part exist; the frame has the whole file's size from the start.
///
/// The blocks are overlays and a background of clear, fixed-size columns, never laid out in them: a block coming or going
/// inside the columns' layout made the cards' lazy stack estimate its height anew from the few cards on screen, three
/// times too tall.
struct DiffCodeColumns: View {
    let rows: [DiffPresentation.Row]
    let digits: Int
    /// `DiffFileView.codeWidth`, measured once per file: this body runs again as blocks come and go.
    let codeWidth: CGFloat
    /// Highlighted lines by row id.
    let styled: [String: AttributedString]?
    /// Changes with the text or its highlight: an unchanged block isn't built again as others come and go.
    let version: String
    /// Written only when a block comes or goes, never per scrolled frame. Nil until laid out once.
    @State private var blocks: Range<Int>?
    @Environment(\.diffBlockProbe) private var probe
    /// Read so a new text size (iOS) sizes the columns and the blocks' lines again.
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        _ = typeSize
        let height = DiffFileView.lineHeight
        let advance = DiffFileView.codeAdvance
        let total = height * CGFloat(rows.count)
        let count = rows.count
        // Kept rows may outlive a file that got shorter by one pass.
        let shown = (blocks ?? 0 ..< 0).clamped(to: 0 ..< DiffLineBlocks.count(rows: count))
        probe?.shown = shown
        return HStack(alignment: .top, spacing: 0) {
            Color.clear
                .frame(width: ceil(CGFloat(2 * digits + 3) * advance), height: total)
                .overlay(alignment: .topLeading) { stack(shown, height: height, column: .gutter) }
                .padding(.leading, Spacing.m)
                .padding(.trailing, Spacing.s)
            ScrollView(.horizontal) {
                Color.clear
                    .frame(width: codeWidth, height: total)
                    .overlay(alignment: .topLeading) { stack(shown, height: height, column: .code) }
                    .padding(.trailing, Spacing.m)
            }
        }
        .background(alignment: .topLeading) { stack(shown, height: height, column: .background) }
        .onGeometryChange(for: Range<Int>.self) { proxy in
            DiffLineBlocks.near(proxy.bounds(of: .scrollView), rows: count, lineHeight: height)
        } action: { blocks = $0 }
    }

    private func stack(_ shown: Range<Int>, height: CGFloat, column: DiffCodeBlock.Column) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(shown, id: \.self) { index in
                DiffCodeBlock(
                    rows: rows[DiffLineBlocks.rows(of: index, count: rows.count)], digits: digits, styled: styled, lineHeight: height,
                    column: column, version: version)
                    .equatable()
                    .offset(y: CGFloat(index * DiffLineBlocks.lines) * height)
            }
        }
    }
}

/// One block's part of one column: a single `Text` (a line isn't a view of its own), or the line backgrounds.
private struct DiffCodeBlock: View, Equatable {
    enum Column { case gutter, code, background }

    let rows: ArraySlice<DiffPresentation.Row>
    let digits: Int
    let styled: [String: AttributedString]?
    let lineHeight: CGFloat
    let column: Column
    let version: String

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.version == rhs.version && lhs.rows.indices == rhs.rows.indices && lhs.column == rhs.column
            && lhs.digits == rhs.digits && lhs.lineHeight == rhs.lineHeight
    }

    var body: some View {
        switch column {
        case .gutter:
            Text(verbatim: DiffFileView.gutter(rows, digits: digits))
                .foregroundStyle(.tertiary)
                .lineHeight(.exact(points: lineHeight))
                .fixedSize()
        case .code:
            Text(DiffFileView.code(rows, styled: styled))
                .lineHeight(.exact(points: lineHeight))
                .fixedSize()
        case .background:
            DiffLineBackgrounds(kinds: rows.map(\.background), lineHeight: lineHeight)
                .frame(height: lineHeight * CGFloat(rows.count))
        }
    }
}
