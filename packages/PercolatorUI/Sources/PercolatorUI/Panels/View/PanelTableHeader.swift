import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A table's headings (#1567, spec "Table"): a click sorts, a menu sorts by one column alone and shows or hides columns. On the Mac
/// they drag to move, and their trailing edge to resize (a double-click there gives the column its own width again). The title's only resizes.
struct PanelTableHeader: View {
    let table: PanelTable
    let layout: PanelTableLayout
    let model: PanelTabModel
    let offset: PanelTableOffset
    @Binding var resizing: PanelColumnResize?
    /// The heading being dragged and where the pointer is, from the first column's start.
    @GestureState private var moving: Moving?
    /// The column whose edge is dragged, as wide as when it began: `layout` follows the drag. Both reset by themselves, a cancelled
    /// drag (its column went, the link dropped) too, which never ends.
    @GestureState private var dragged: PanelColumnResize?
    @State private var title = Title()
    @Environment(\.panelGeometry) private var geometry

    /// How wide the title's column is now: read by a drag only, so a resize of the pane redraws nothing for it.
    @MainActor private final class Title { var width: CGFloat? }

    struct Moving: Equatable {
        let column: String
        let x: CGFloat
    }

    /// The columns that stay and the others: a drag is placed in its column's own.
    private static func space(held: Bool) -> String { held ? "panel-table-held" : "panel-table-columns" }

    private var drags: Bool { geometry.tableHeadingsDrag && model.canSetColumns }

    var body: some View {
        let chosen = model.chosenSort
        let line = moving.map { layout.dropLine(before: layout.dropTarget(at: $0.x)) }
        PanelTableRowLayout(title: layout.titleWidth.map { $0 + layout.heldWidth }, parts: [layout.restWidth]) {
            HStack(spacing: 0) {
                heading(PanelTable.titleColumn, title: PanelTableRules.title(of: table)?.title ?? PanelText.titleHeading, chosen: chosen)
                    .padding(.trailing, geometry.tableCellPadding)
                    .overlay(alignment: .trailing) { edge(PanelTable.titleColumn) { title.width ?? geometry.tableTitleMinWidth } }
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { title.width = $0 }
                headings(layout.held, held: true, chosen: chosen)
            }
            .overlay(alignment: .trailing) { if let line, line <= layout.heldWidth { dropLine.offset(x: line - layout.heldWidth) } }
            .modifier(PanelTablePin(active: layout.sticky > 0))
            headings(layout.rest, held: false, chosen: chosen)
                .overlay(alignment: .leading) { if let line, line > layout.heldWidth { dropLine.offset(x: line - layout.heldWidth) } }
                .modifier(PanelTableClip(active: layout.sticky > 0))
        }
        .padding(.horizontal, geometry.tableInset)
        .frame(height: geometry.tableHeaderHeight)
        .accessibilityElement(children: .contain)
        .onChange(of: dragged == nil) { _, ended in if ended { resizing = nil } }
    }

    private func headings(_ columns: [PanelTableLayout.Column], held: Bool, chosen: [PanelTableSort]) -> some View {
        HStack(spacing: 0) {
            ForEach(columns) { column in
                heading(column.id, title: column.spec.title, chosen: chosen, column: column)
                    .padding(.horizontal, geometry.tableCellPadding)
                    .frame(width: column.width, height: geometry.tableHeaderHeight, alignment: .leading)
                    .contentShape(Rectangle())
                    .opacity(moving?.column == column.id ? 0.4 : 1)
                    .gesture(move(column, held: held), isEnabled: drags)
                    .overlay(alignment: .trailing) { edge(column.id) { column.width } }
            }
        }
        .coordinateSpace(.named(Self.space(held: held)))
    }

    private func heading(_ id: String, title: String, chosen: [PanelTableSort], column: PanelTableLayout.Column? = nil) -> some View {
        PanelHeadingView(
            title: title, sort: PanelHeadingSort.of(id, chosen: chosen, program: table.sort),
            sorts: PanelTableRules.isSortable(id, in: table) ? { model.clickSort(id) } : nil)
            .contextMenu { menu(id, title: title, chosen: chosen) }
            .accessibilityActions {
                if model.canSetColumns {
                    if geometry.tableHeadingsDrag { adjustments(id) { column?.width ?? self.title.width ?? geometry.tableTitleMinWidth } }
                    if let column { Button(PanelText.hideColumn(title)) { set(column.spec, hidden: true) } }
                }
            }
            .accessibilityIdentifier(PanelIDs.heading(id))
    }

    @ViewBuilder private func menu(_ id: String, title: String, chosen: [PanelTableSort]) -> some View {
        if PanelTableRules.isSortable(id, in: table) {
            Button(PanelText.sortOnly(by: title)) { model.setSort([PanelTableSort(column: id)]) }
        }
        if !chosen.isEmpty { Button(PanelText.clearSorting) { model.setSort([]) } }
        if model.canSetColumns {
            Section(PanelText.columns) {
                ForEach(PanelTableRules.columns(of: table, saved: model.savedColumns)) { spec in
                    Toggle(spec.title, isOn: Binding(
                        get: { !PanelTableRules.isHidden(spec, saved: model.savedColumns) }, set: { set(spec, hidden: !$0) }))
                }
            }
        }
    }

    /// What dragging does, for VoiceOver.
    @ViewBuilder private func adjustments(_ column: String, width: @escaping () -> CGFloat) -> some View {
        if let left = PanelTableRules.moving(column, right: false, in: table, saved: model.savedColumns) {
            Button(PanelText.moveLeft) { model.setColumns(left) }
        }
        if let right = PanelTableRules.moving(column, right: true, in: table, saved: model.savedColumns) {
            Button(PanelText.moveRight) { model.setColumns(right) }
        }
        Button(PanelText.makeWider) { resize(column, to: width() * 1.25) }
        Button(PanelText.makeNarrower) { resize(column, to: width() * 0.8) }
    }

    private func set(_ spec: PanelColumnSpec, hidden: Bool) {
        model.setColumns(PanelTableRules.setting(spec, hidden: hidden, saved: model.savedColumns))
    }

    /// `title`: the title's column gets that width too.
    private func resize(_ column: String, to width: CGFloat?, title: CGFloat? = nil) {
        let isTitle = column == PanelTable.titleColumn
        let width = width.map { isTitle ? max($0, geometry.tableTitleLeastWidth) : PanelTableLook.clamped($0, geometry: geometry) }
        var columns = PanelTableRules.resizing(column, to: width.map { Double($0.rounded()) }, saved: model.savedColumns)
        if let title, !isTitle { columns = PanelTableRules.resizing(PanelTable.titleColumn, to: Double(title.rounded()), saved: columns) }
        model.setColumns(columns)
    }

    private func move(_ column: PanelTableLayout.Column, held: Bool) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.space(held: held)))
            .updating($moving) { drag, moving, _ in
                moving = Moving(column: column.id, x: layout.place(drag.location.x, inHeld: held, scrolled: offset.x))
            }
            .onEnded { drag in
                let before = layout.dropTarget(at: layout.place(drag.location.x, inHeld: held, scrolled: offset.x))
                model.setColumns(PanelTableRules.moving(column.id, before: before, in: table, saved: model.savedColumns))
            }
    }

    private var dropLine: some View { Rectangle().fill(.tint).frame(width: Spacing.xxs).accessibilityHidden(true) }

    @ViewBuilder private func edge(_ column: String, width: @escaping () -> CGFloat) -> some View {
        if drags {
            Color.clear
                .frame(width: geometry.tableEdgeWidth)
                .overlay(alignment: .trailing) { Rectangle().fill(.separator).frame(width: 1).padding(.vertical, Spacing.s) }
                .contentShape(Rectangle())
                #if os(macOS)
                .pointerStyle(.columnResize)
                #endif
                .gesture(resize(column, from: width))
                .simultaneousGesture(TapGesture(count: 2).onEnded { resize(column, to: nil) })
                .accessibilityHidden(true)
                .accessibilityIdentifier(PanelIDs.headingEdge(column))
        }
    }

    private func resize(_ column: String, from width: @escaping () -> CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .updating($dragged) { _, dragged, _ in
                if dragged?.column != column { dragged = PanelColumnResize(column: column, width: width(), title: title.width) }
            }
            .onChanged { drag in
                let start = dragged?.column == column ? dragged : nil
                resizing = PanelColumnResize(
                    column: column, width: (start?.width ?? width()) + drag.translation.width, title: start?.title ?? title.width)
            }
            .onEnded { _ in
                if let resizing, resizing.column == column { resize(column, to: resizing.width, title: resizing.title) }
                resizing = nil
            }
    }
}

/// One heading: its title and, sorted by it, an arrow and its place among two.
private struct PanelHeadingView: View {
    let title: String
    let sort: PanelHeadingSort?
    /// nil = the program doesn't sort by it.
    let sorts: (() -> Void)?

    var body: some View {
        let chosen = sort?.chosen == true
        HStack(spacing: Spacing.xs) {
            Text(title).lineLimit(1).fontWeight(chosen ? .semibold : .medium)
                .foregroundStyle(chosen ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            if let sort {
                HStack(spacing: 1) {
                    Image(systemName: sort.descending ? "chevron.down" : "chevron.up").imageScale(.small)
                    if let place = sort.place { Text("\(place)").monospacedDigit() }
                }
                .foregroundStyle(chosen ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                .fixedSize()
            }
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .help(title)
        .onTapGesture { sorts?() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(PanelText.sortValue(sort))
        .accessibilityAddTraits(sorts == nil ? .isHeader : [.isHeader, .isButton])
        .accessibilityAction(.default) { sorts?() }
    }
}
