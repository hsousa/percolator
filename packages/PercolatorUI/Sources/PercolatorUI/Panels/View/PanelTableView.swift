import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A panel table (#1567, spec "Table"): columns where the pane has room for them, else (a phone, a narrow iPad pane) the same
/// rows as a list.
struct PanelTableView: View {
    let table: PanelTable
    let runner: PanelActionRunner
    @Environment(\.panelGeometry) private var geometry
    /// nil before the first layout, where a pane may be too narrow. Never the width itself (#1676).
    @State private var hasColumns: Bool?

    var body: some View {
        Group {
            switch geometry.tableMinWidth == 0 ? true : hasColumns {
            case true?: PanelListView(list: table.list, runner: runner, table: table)
            case false?:
                let saved = runner.model.savedColumns
                PanelListView(list: PanelTableLook.rows(of: table, saved: saved), runner: runner)
                    .environment(\.panelActionKeys, PanelTableLook.actionKeys(of: table, saved: saved))
            case nil: Color.clear
            }
        }
        .onGeometryChange(for: Bool?.self) { [geometry] proxy in
            proxy.size.width > 0 ? PanelTableLook.hasColumns(width: proxy.size.width, geometry: geometry) : nil
        } action: { hasColumns = $0 ?? hasColumns }
    }
}

/// The columns' own widths of the tree shown: finding them reads every cell, and a click or a drag asks again.
@MainActor final class PanelTableWidths {
    private struct Key: Equatable {
        let columns: [PanelColumnSpec]
        let updated: Date
        let geometry: PanelGeometry
    }
    private var kept: (key: Key, widths: [String: CGFloat])?

    func own(of table: PanelTable, at updated: Date?, geometry: PanelGeometry) -> [String: CGFloat] {
        guard let updated else { return PanelTableLook.ownWidths(of: table, geometry: geometry) }
        let key = Key(columns: table.columns, updated: updated, geometry: geometry)
        if let kept, kept.key == key { return kept.widths }
        let widths = PanelTableLook.ownWidths(of: table, geometry: geometry)
        kept = (key, widths)
        return widths
    }
}

/// The headings over the rows, scrolling sideways together once the pane is narrower than the columns. The rows scroll down in their
/// own native list: its groups' headers stay under the headings.
struct PanelTableSurface<Rows: View>: View {
    let table: PanelTable
    let layout: PanelTableLayout
    let runner: PanelActionRunner
    @Binding var resizing: PanelColumnResize?
    @ViewBuilder let rows: Rows
    @Environment(\.panelGeometry) private var geometry
    @State private var offset = PanelTableOffset()

    var body: some View {
        PanelTableStack {
            if let header = table.list.header, !header.isEmpty {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(header.prefix(2).enumerated()), id: \.offset) { index, node in
                            PanelHeaderNode(node: node, runner: runner)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, geometry.tableInset)
                                .padding(.vertical, geometry.rowVerticalPadding)
                                .accessibilityIdentifier(PanelIDs.header(index))
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .overlay(alignment: .bottom) { Divider() }
            }
            ScrollView(.horizontal) {
                VStack(spacing: 0) {
                    PanelTableHeader(table: table, layout: layout, model: runner.model, offset: offset, resizing: $resizing)
                    Divider()
                    rows
                        #if os(macOS)
                        .background { PanelTableScroller(holdsRows: layout.sticky > 0) }
                        #endif
                }
                .containerRelativeFrame(.horizontal, alignment: .leading) { [least = layout.minWidth(geometry)] length, _ in max(length, least) }
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x + $0.contentInsets.leading } action: { offset.scrolled(to: $1) }
            .onScrollGeometryChange(for: CGFloat.self) { [inset = geometry.tableInset] in
                max(0, $0.containerSize.width - $0.contentInsets.leading - $0.contentInsets.trailing - 2 * inset)
            } action: { offset.fits(width: $1) }
            .environment(\.panelTableOffset, offset)
            .overlay(alignment: .leading) {
                if layout.sticky > 0 { PanelTableEdge(offset: offset).offset(x: geometry.tableInset + layout.leadWidth(geometry)) }
            }
        }
    }
}

/// How far a table's columns are scrolled. The rows can't ask their geometry: each is hosted on its own in the list, and a scroll
/// around the list doesn't reach it.
@MainActor @Observable final class PanelTableOffset {
    private(set) var x: CGFloat = 0
    private(set) var isScrolled = false
    /// The pane's width between the insets, for texts that belong to no column; nil before the first layout. In steps, rounded down:
    /// followed exactly, each step of a resize laid out every group again (a fifth of its cost).
    private(set) var room: CGFloat?
    static let roomStep: CGFloat = 40

    func fits(width: CGFloat) {
        let room = max(min(width, Self.roomStep), (width / Self.roomStep).rounded(.down) * Self.roomStep)
        if self.room != room { self.room = room }
    }

    func scrolled(to x: CGFloat) {
        let x = max(0, x)
        if self.x != x { self.x = x }
        if isScrolled != (x > 0.5) { isScrolled = x > 0.5 }
    }
}

extension EnvironmentValues {
    @Entry var panelTableOffset: PanelTableOffset?
    /// A table's drawn as rows; else as `PanelIDs.action`.
    @Entry var panelActionKeys = PanelActionKeys()
}

/// Where the columns that stay end, once others are scrolled under them. One for the whole table: rows draw nothing for it.
private struct PanelTableEdge: View {
    let offset: PanelTableOffset

    var body: some View {
        HStack(spacing: 0) {
            Rectangle().fill(.separator).frame(width: 1)
            LinearGradient(colors: [.black.opacity(0.14), .clear], startPoint: .leading, endPoint: .trailing).frame(width: Spacing.m)
        }
        .opacity(offset.isScrolled ? 1 : 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Keeps the columns that stay, or a group's header, at the leading edge while the others scroll under it.
struct PanelTablePin: ViewModifier {
    var active = true
    @Environment(\.panelTableOffset) private var offset

    func body(content: Content) -> some View { content.offset(x: active ? offset?.x ?? 0 : 0) }
}

/// The native list's line under a row starts where the row's content does, and stays there while the columns scroll. Without a guide it
/// would start at the row's first native text. On the Mac `PanelTableScroller` holds it: a guide that moves costs half a frame more.
struct PanelTableLine: ViewModifier {
    let active: Bool
    @Environment(\.panelTableOffset) private var offset

    func body(content: Content) -> some View {
        #if os(macOS)
        content.alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        #else
        let x = active ? offset?.x ?? 0 : 0
        content.alignmentGuide(.listRowSeparatorLeading) { _ in x }
        #endif
    }
}

/// Cuts the columns where the held ones stand: nothing has to cover them, so a selected row's own highlight shows whole.
struct PanelTableClip: ViewModifier {
    let active: Bool
    @Environment(\.panelTableOffset) private var offset

    func body(content: Content) -> some View {
        let x = active ? offset?.x ?? 0 : 0
        // Once columns scroll, the title is at its least width: they start where it ends.
        content.mask(alignment: .leading) { Rectangle().offset(x: x) }
            // A mask alone leaves what it hides clickable, over the title.
            .contentShape(PanelTableUncut(x: x))
    }
}

private struct PanelTableUncut: Shape {
    let x: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX + x, y: rect.minY, width: max(0, rect.width - x), height: rect.height))
    }
}

/// A text of a group (its header, its footer, what an empty one says) in a table: held as the titles are, and as wide as the pane at
/// most, for it never scrolls.
struct PanelTableText: ViewModifier {
    @Environment(\.panelTableOffset) private var offset

    func body(content: Content) -> some View {
        if let offset {
            content.frame(maxWidth: offset.room, alignment: .leading).modifier(PanelTablePin())
        } else {
            content
        }
    }
}

/// The header nodes, if any, over the rest: at most this part of the height, scrolling by themselves, so rows stay in sight.
struct PanelTableStack: Layout {
    static let headerPart: CGFloat = 0.4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for (index, subview) in subviews.enumerated() {
            let left = bounds.maxY - y
            let height = index == subviews.count - 1
                ? left : min(subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height, left * Self.headerPart)
            subview.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: height))
            y += height
        }
    }
}

/// Touch: a table's rows and groups' headers start and end where its headings do, and a row is as high as its line. The list's own
/// insets follow the screen's margins. The Mac's are the same already.
struct PanelTableRowInsets: ViewModifier {
    let active: Bool
    /// nil = the list's.
    var vertical: CGFloat? = 0
    @Environment(\.panelGeometry) private var geometry

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .listRowInsets(.horizontal, active ? geometry.tableInset : nil)
            .listRowInsets(.vertical, active ? vertical : nil)
        #else
        content
        #endif
    }
}

/// A row or the headings: the title's part, then the others side by side. All are its own subviews: no stack
/// more in every row.
struct PanelTableRowLayout: Layout {
    /// nil = what the others leave.
    let title: CGFloat?
    let parts: [CGFloat]

    private func widths(in width: CGFloat) -> [CGFloat] { [title ?? max(0, width - parts.reduce(0, +))] + parts }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? parts.reduce(title ?? 0, +)
        let height = zip(subviews, widths(in: width)).map { subview, width in
            subview.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths(in: bounds.width)) {
            subview.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width
        }
    }

    // None: by default each is asked of both parts and all in them.
    func explicitAlignment(
        of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGFloat? { nil }

    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGFloat? { nil }
}

/// One table row (spec "Table"): [disclosure] [check] [icon] title, subtitle, [its actions' mark], then a cell per column, on one line.
/// One accessibility element reading each cell after its heading; the cells' actions are custom actions.
struct PanelTableRowView: View {
    let row: PanelRow
    let columns: PanelTableLayout
    let runner: PanelActionRunner
    let selected: Bool
    var onTap: (() -> Void)?
    var outline: PanelOutlineRow?
    @Environment(\.panelGeometry) private var geometry
    @Environment(\.panelProbe) private var probe
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(macOS)
    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.panelDraws) private var drawing

    /// At rest, its texts and its cells are a drawing each (`PanelDrawn`).
    private var rests: Bool { drawing && !selected && prominence != .increased && layoutDirection == .leftToRight }
    #endif

    private var model: PanelTabModel { runner.model }
    /// The shown cells with an action, in column order; none in a disabled row.
    private var links: [(column: PanelTableLayout.Column, action: PanelAction)] {
        row.disabled == true ? [] : columns.columns.compactMap { column in row.cells?[column.id]?.action.flatMap { $0.disabled == true ? nil : (column, $0) } }
    }

    var body: some View {
        // swiftlint:disable:next redundant_discardable_let - a view builder takes no Void statement
        let _ = probe?.bodies += 1
        let status = PanelActMarks.rowStatus(row, in: model)
        PanelTableRowLayout(title: columns.titleWidth, parts: columns.held.isEmpty ? [columns.restWidth] : [columns.heldWidth, columns.restWidth]) {
            HStack(spacing: geometry.rowSpacing) {
                if let outline { PanelRowDisclosure(outline: outline, toggle: toggle) }
                if row.check != nil { PanelRowCheck(row: row, model: model) }
                title.frame(maxWidth: .infinity, alignment: .leading)
                if let status { PanelRowStatusMark(status: status) }
            }
            .padding(.trailing, geometry.tableCellPadding)
            .clipped()
            .modifier(PanelTablePin(active: columns.sticky > 0))
            if !columns.held.isEmpty { cells(columns.held, width: columns.heldWidth).modifier(PanelTablePin()) }
            cells(columns.rest, width: columns.restWidth).modifier(PanelTableClip(active: columns.sticky > 0))
        }
        .padding(.vertical, geometry.rowVerticalPadding)
        .frame(minHeight: geometry.rowMinHeight)
        .opacity(row.disabled == true ? 0.5 : 1)
        .contentShape(Rectangle())
        .modifier(PanelTableLine(active: columns.sticky > 0))
        .accessibilityElement(children: .combine)
        .help(row.title)
        .accessibilityLabel(PanelText.rowLabel(row, columns: columns.columns, now: .now))
        .accessibilityValue(PanelText.rowValue(selected: selected, status: status ?? cellStatus, outline: outline))
        .accessibilityIdentifier(PanelIDs.row(row.id))
        .accessibilityActions {
            PanelRowActions(row: row, runner: runner, outline: outline, toggle: toggle)
            ForEach(links, id: \.column.id) { column, action in
                Button(action.title) { runner.perform(action, id: PanelIDs.cell(row.id, column.id), rows: [row.id]) }
            }
        }
        .modifier(PanelRowTapping(onTap: onTap))
    }

    private var cellStatus: PanelRowStatus? {
        links.lazy.compactMap { PanelActMarks.cellStatus(row: row.id, column: $0.column.id, action: $0.action, in: model) }.first
    }

    private func toggle() {
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { model.toggleCollapsed(row) }
    }

    @ViewBuilder private var title: some View {
        #if os(macOS)
        if rests, PanelDrawn.draws(titleOf: row) {
            PanelDrawnTableTitle(row: row)
        } else {
            titleViews.frame(minHeight: PanelDrawn.tableRow(geometry))
        }
        #else
        titleViews
        #endif
    }

    private var titleViews: some View {
        HStack(spacing: geometry.rowSpacing) {
            if let icon = row.icon { PanelIconView(icon: icon) }
            HStack(spacing: Spacing.s) {
                Text(row.title).font(.headline).lineLimit(1).layoutPriority(1)
                if let subtitle = row.subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }

    /// The row reads them: combined, a lone link would be what VoiceOver's press on the row does.
    private func cells(_ columns: [PanelTableLayout.Column], width: CGFloat) -> some View {
        cellContent(columns).frame(width: width, alignment: .leading).frame(maxHeight: .infinity).accessibilityHidden(true)
    }

    /// The cells with an action are views always: they are clicked.
    @ViewBuilder private func cellContent(_ columns: [PanelTableLayout.Column]) -> some View {
        #if os(macOS)
        if rests, PanelDrawn.draws(cellsOf: row, columns: columns) {
            let linked = Set(links.map(\.column.id))
            ZStack(alignment: .leading) {
                PanelDrawnCells(row: row, columns: columns)
                ForEach(columns.filter { linked.contains($0.id) }) { column in cell(column).offset(x: column.x) }
            }
        } else {
            cellViews(columns)
        }
        #else
        cellViews(columns)
        #endif
    }

    private func cellViews(_ columns: [PanelTableLayout.Column]) -> some View {
        HStack(spacing: 0) { ForEach(columns) { cell($0) } }
    }

    private func cell(_ column: PanelTableLayout.Column) -> some View {
        PanelCellView(cell: row.cells?[column.id], column: column, row: row, runner: runner)
    }
}

/// A row's value in one column; one with an action is a link.
struct PanelCellView: View {
    let cell: PanelCell?
    let column: PanelTableLayout.Column
    let row: PanelRow
    let runner: PanelActionRunner
    @Environment(\.panelGeometry) private var geometry

    var body: some View {
        // A stack: a blank cell keeps its column's place.
        HStack(spacing: 0) { content }
            .padding(.horizontal, geometry.tableCellPadding)
            .frame(width: column.width, alignment: .leading)
            .clipped()
    }

    @ViewBuilder private var content: some View {
        if let cell {
            if let action = cell.action, row.disabled != true, action.disabled != true {
                PanelCellLink(cell: cell, action: action, id: PanelIDs.cell(row.id, column.id), column: column, row: row, runner: runner)
            } else {
                PanelCellContent(cell: cell, width: column.width)
            }
        }
    }
}

private struct PanelCellLink: View {
    let cell: PanelCell
    let action: PanelAction
    let id: String
    let column: PanelTableLayout.Column
    let row: PanelRow
    let runner: PanelActionRunner
    @State private var hovered = false

    var body: some View {
        let status = PanelActMarks.cellStatus(row: row.id, column: column.id, action: action, in: runner.model)
        HStack(spacing: Spacing.xs) {
            Button { runner.perform(action, id: id, rows: [row.id]) } label: {
                PanelCellContent(cell: cell, width: column.width, isLink: true)
                    .underline(hovered)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .clickablePointer()
            .onHover { hovered = $0 }
            .disabled(status == .busy)
            .help(action.title)
            .accessibilityIdentifier(id)
            if let status { PanelRowStatusMark(status: status) }
        }
    }
}

/// A cell's value, then its badges, folding by the column's width.
struct PanelCellContent: View {
    let cell: PanelCell
    let width: CGFloat
    var isLink = false

    var body: some View {
        let badges = cell.badges ?? []
        HStack(spacing: Spacing.s) {
            if let value = cell.value {
                PanelAccessoryView(accessory: value, inCell: true, isLink: isLink)
            } else if badges.isEmpty, let action = cell.action {
                PanelAccessoryView(accessory: .text(action.title), inCell: true, isLink: isLink)
            }
            if !badges.isEmpty { PanelSubtitleLine(subtitle: nil, badges: badges, badgeWidth: width) }
        }
    }
}
