import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A panel list (spec "List, section, row"): native `List` with the program's sections and rows, this client's
/// selection, and the selected row's detail beside the list (wide), over it (a narrow Mac region) or in a sheet, closed by
/// its Close button, Esc or a click on empty space. Click selects (selection `none`: only to show a detail), double-click or ↵ runs the row's first action, Space toggles its check (no detail) or its
/// detail, ⌘⌫ runs a destructive action through its confirmation. Touch (#1422): a tap follows `PanelListRules.tap`
/// (the detail, else the first action), edit mode (Select) selects.
struct PanelListView: View {
    let list: PanelList
    let runner: PanelActionRunner
    /// The table `list` belongs to (#1567), drawn in columns; nil = a list.
    var table: PanelTable?
    @Environment(\.panelGeometry) private var geometry
    @Environment(\.panelActionKeys) private var keys
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Room for a detail beside the list; nil before the first layout. Never the width itself (#1676): each step of a resize
    /// would build the list again.
    @State private var wide: Bool?
    @State private var detailHidden = false
    /// The native list dropped its selection, the model kept it: for one update the list hears so, else it never shows it again.
    @State private var dropped = false
    /// The floating detail covers a wide table, until it closes.
    @State private var expanded = false
    @State private var resizing: PanelColumnResize?
    @State private var tableWidths = PanelTableWidths()
    /// How many of a table's columns the pane has room to hold: the count, never the width (#1676).
    @State private var sticky = 1
    @FocusState private var focused: Bool

    private var model: PanelTabModel { runner.model }
    private var mode: PanelSelection { list.selection ?? .none }

    var body: some View {
        let rows = rows
        let shown = shownRow(in: rows)
        let keepsRoom = table == nil && PanelListRules.keepsDetailRoom(list)
        PanelDetailHost(
            placement: placement, shown: shown.map { PanelShownItem(id: $0) }, runner: runner, rowDepth: PanelListRules.deepest(list),
            placeholder: keepsRoom ? placeholder(rows) : nil, expanded: table != nil && wide == true ? $expanded : nil,
            dismiss: dismiss, runPrimary: { primaryAction([$0]) },
            content: {
                if let table {
                    let layout = tableLayout(table)
                    // The columns' scroll ends where a trailing detail starts, or it would cover the last ones for good. At once, as the board's.
                    let trails = shown != nil && placement == .trailing
                    PanelUncoveredLayout(trails: trails, geometry: geometry) {
                        PanelTableSurface(table: table, layout: layout, runner: runner, resizing: $resizing) { list(rows, columns: layout) }
                            // Not during a drag: a column that leaves the held ones would take the edge being dragged with it.
                            .onGeometryChange(for: Int?.self) { [geometry, wanted = table.sticky ?? 1, drags = resizing != nil] proxy in
                                drags || proxy.size.width <= 0 ? nil : layout.sticky(wanted: wanted, width: proxy.size.width, geometry: geometry)
                            } action: { sticky = $0 ?? sticky }
                    }
                    .transaction(value: trails) { $0.animation = nil }
                } else {
                    list(rows, columns: nil)
                }
            })
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: shown != nil)
        .onGeometryChange(for: Bool?.self) { [geometry, floats = table != nil] proxy in
            proxy.size.width > 0 ? PanelListRules.isWide(proxy.size.width, board: floats, geometry: geometry) : nil
        } action: { wide = $0 }
        .onChange(of: model.selection) { detailHidden = false }
        .onChange(of: shown == nil) { _, gone in if gone { expanded = false } }
    }

    private var rows: [PanelRow] {
        PanelListRules.visibleRows(list.sections, isCollapsed: { model.isCollapsed($0) }, isRowCollapsed: { model.isCollapsed($0) })
    }

    private var placement: PanelDetailPlacement {
        PanelListRules.detailPlacement(wide: wide == true, board: table != nil, expanded: expanded, geometry: geometry)
    }

    private func tableLayout(_ table: PanelTable) -> PanelTableLayout {
        PanelTableLook.layout(
            of: table, saved: model.savedColumns, own: tableWidths.own(of: table, at: model.view?.updatedAt, geometry: geometry),
            resizing: resizing, sticky: sticky, geometry: geometry)
    }

    /// The row whose detail shows. None before the first layout: a wide pane would open a sheet first.
    private func shownRow(in rows: [PanelRow]) -> String? {
        guard wide != nil, !detailHidden, let row = PanelListRules.detailRow(selection: model.selection, in: rows),
              model.shownDetail(of: row.id) != nil else { return nil }
        // Edit mode never opens a sheet over the rows being picked.
        return placement == .sheet && runner.selecting ? nil : row.id
    }

    /// The selected row whose detail was closed or hidden (Space): a click on it changes no selection, so the row takes it.
    private func closedRow(in rows: [PanelRow]) -> String? {
        guard detailHidden, geometry.rowActions == .menu, let row = PanelListRules.detailRow(selection: model.selection, in: rows),
              model.shownDetail(of: row.id) != nil else { return nil }
        return row.id
    }

    private func placeholder(_ rows: [PanelRow]) -> String {
        if let row = PanelListRules.detailRow(selection: model.selection, in: rows), !PanelListRules.hasDetail(row) {
            return String(localized: "No details to show", bundle: #bundle)
        }
        return String(localized: "Select a row to see its details", bundle: #bundle)
    }

    /// The selection clears, and the list takes the keys. Over a multi-selection list the row stays selected, so a ⌘-click
    /// can add to it.
    private func dismiss() {
        if mode == .multi, placement == .covering {
            focused = true
            return withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { detailHidden = true }
        }
        clear()
    }

    /// Never `withAnimation` around `select` (#1690): SwiftUI first applies what waits (the focus), which can redraw this view
    /// with the old selection and lose the new one. The body's `.animation(value:)` moves the detail.
    private func clear() {
        if placement != .sheet { focused = true }
        model.select([])
    }

    /// A click on `closedRow`, which the native list may not get: a plain one opens the detail again, a ⌘-click still
    /// takes the row out of the selection.
    private func clickClosed(_ id: String) {
        #if os(macOS)
        let modifiers = (NSApp.currentEvent?.modifierFlags ?? []).intersection([.command, .shift, .control, .option])
        if modifiers == .command { return model.select(model.selection.subtracting([id])) }
        guard modifiers.isEmpty else { return }
        focused = true
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { detailHidden = false }
        #endif
    }

    /// A tap or double-click's primary action. Touch (outside edit mode) follows `PanelListRules.tap`; the Mac's
    /// double-click (or ↵) runs the row's first action.
    private func primaryAction(_ ids: Set<String>) {
        guard ids.count == 1, let id = ids.first, let row = model.row(id) else { return }
        guard geometry.rowActions == .swipe else {
            guard let (action, index) = PanelListRules.primaryAction(of: row) else { return }
            runner.perform(action, id: PanelIDs.action(row.id, index), rows: [row.id])
            return
        }
        switch PanelListRules.tap(on: row, placement: placement) {
        case .select:
            model.select([row.id])
        case .run(let index):
            guard let action = row.actions?[index] else { return }
            runner.perform(action, id: PanelIDs.action(row.id, index), rows: [row.id])
        case .none:
            break
        }
    }

    /// `columns`: a table's; its header nodes stand above its headings.
    private func list(_ rows: [PanelRow], columns: PanelTableLayout?) -> some View {
        let closed = closedRow(in: rows)
        return List(selection: selection) {
            ForEach(Array((columns == nil ? list.header ?? [] : []).prefix(2).enumerated()), id: \.offset) { index, node in
                PanelHeaderNode(node: node, runner: runner)
                    .accessibilityIdentifier(PanelIDs.header(index))
                    .selectionDisabled()
            }
            ForEach(list.sections) { section in
                if !section.rows.isEmpty || section.emptyText != nil {
                    sectionView(section, columns: columns, closed: closed)
                }
            }
        }
        #if os(iOS)
        .modifier(PanelListStyle(isTable: columns != nil))
        #else
        .listStyle(.inset)
        .contentMargins(.top, columns == nil ? nil : 0, for: .scrollContent)
        .background { PanelListOverdraw() }
        #endif
        // Touch rows take their tap themselves (`PanelRowView.onTap`): iOS doesn't run this primary action on a tap
        // outside edit mode.
        .contextMenu(
            forSelectionType: String.self, menu: { ids in contextMenu(for: ids) },
            primaryAction: geometry.rowActions == .swipe ? nil : { ids in primaryAction(ids) })
        #if os(iOS)
        // Touch multi-selection (#1422): taps select only in edit mode (Select in the ⋯ menu).
        .environment(\.editMode, .constant(runner.selecting ? .active : .inactive))
        #endif
        .focused($focused)
        .onKeyPress(.space) {
            // A header form's field holds focus: the space is typing.
            guard model.editingForm == nil, let row = PanelListRules.detailRow(selection: model.selection, in: rows) else { return .ignored }
            if row.detail == nil, row.lazyDetail != true, row.check != nil {
                model.flipCheck(row)
            } else {
                withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { detailHidden.toggle() }
            }
            return .handled
        }
        .onKeyPress(.leftArrow) { outlineKey(.left) }
        .onKeyPress(.rightArrow) { outlineKey(.right) }
        #if os(macOS)
        .onDeleteCommand {
            guard let row = PanelListRules.detailRow(selection: model.selection, in: rows),
                  let (action, index) = PanelListRules.destructiveAction(of: row) else { return }
            runner.performConfirmed(action, id: PanelIDs.action(row.id, index), rows: [row.id])
        }
        #endif
    }

    private func sectionView(_ section: PanelSection, columns: PanelTableLayout?, closed: String?) -> some View {
        Section {
            if !model.isCollapsed(section) {
                if section.rows.isEmpty, let emptyText = section.emptyText {
                    Text(emptyText).foregroundStyle(.secondary).modifier(PanelTableText()).modifier(PanelTableRowInsets(active: columns != nil)).selectionDisabled()
                }
                let nests = PanelListRules.nests(section.rows)
                ForEach(PanelListRules.outline(section.rows) { model.isCollapsed($0) }) { item in
                    let row = item.row
                    PanelSingleView {
                        let selected = model.selection.contains(row.id)
                        let onTap = geometry.rowActions == .swipe && !runner.selecting ? { primaryAction([row.id]) } : nil
                        if let columns {
                            PanelTableRowView(row: row, columns: columns, runner: runner, selected: selected, onTap: onTap, outline: nests ? item : nil)
                        } else {
                            PanelRowView(row: row, runner: runner, selected: selected, onTap: onTap, outline: nests ? item : nil)
                        }
                    }
                    // Not simultaneous: a click on the row's check, chevron or link is theirs alone.
                    .gesture(TapGesture().onEnded { clickClosed(row.id) }, isEnabled: closed == row.id)
                    .modifier(PanelTableRowInsets(active: columns != nil))
                    .tag(row.id)
                    .selectionDisabled(row.disabled == true)
                }
            }
        } header: {
            // The id goes on the header only: on the Section it overrides every row's own id.
            sectionHeader(section).modifier(PanelTableText()).modifier(PanelTableRowInsets(active: columns != nil, vertical: nil))
                .accessibilityIdentifier(PanelIDs.section(section.id))
        } footer: {
            if let footer = section.footer, !model.isCollapsed(section) {
                Text(footer).font(.footnote).foregroundStyle(.secondary).modifier(PanelTableText())
            }
        }
    }

    @ViewBuilder private func sectionHeader(_ section: PanelSection) -> some View {
        if section.collapsible == true {
            Button {
                withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { model.toggleCollapsed(section) }
            } label: {
                HStack(spacing: Spacing.xs) {
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(model.isCollapsed(section) ? 0 : 90))
                        .accessibilityHidden(true)
                    Text(section.title ?? "")
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(model.isCollapsed(section)
                ? String(localized: "Collapsed", bundle: #bundle) : String(localized: "Expanded", bundle: #bundle))
        } else if let title = section.title {
            Text(title)
        }
    }

    /// ←/→ on the one selected row (#1436, `PanelListRules.outlineMove`); a header form's field keeps its arrows.
    private func outlineKey(_ key: PanelOutlineKey) -> KeyPress.Result {
        guard model.editingForm == nil else { return .ignored }
        let outline = list.sections.filter { !model.isCollapsed($0) }.flatMap { PanelListRules.outline($0.rows) { model.isCollapsed($0) } }
        guard let move = PanelListRules.outlineMove(key, selection: model.selection, in: outline) else { return .ignored }
        let motion = Motion.toggle(reduceMotion: reduceMotion)
        switch move {
        case .expand(let id): withAnimation(motion) { model.row(id).map { model.setCollapsed($0, false) } }
        case .collapse(let id): withAnimation(motion) { model.row(id).map { model.setCollapsed($0, true) } }
        case .select(let id): model.select([id])
        }
        return .handled
    }

    /// Single: the clicked row only; none: the clicked row too, only to show its detail; multi: as the list gives it. A click
    /// on empty space selects nothing: it closes the detail, which may ask first.
    private var selection: Binding<Set<String>> {
        Binding(
            get: { dropped ? [] : model.selection },
            set: { new in
                if new.isEmpty, let shown = shownRow(in: rows) {
                    runner.closeDetail(shown, dismiss: clear)
                    if !model.selection.isEmpty {
                        dropped = true
                        Task { @MainActor in dropped = false }
                    }
                    return
                }
                switch mode {
                case .multi: model.select(new)
                case .single, .none:
                    let added = new.subtracting(model.selection)
                    model.select((added.first ?? new.first).map { [$0] } ?? [])
                }
            })
    }

    /// One row: its actions. A multi-selection: a submenu per row (an action is its row's own, never the selection's).
    @ViewBuilder private func contextMenu(for ids: Set<String>) -> some View {
        let rows = PanelListRules.menuRows(ids, in: PanelListRules.visibleRows(
            list.sections, isCollapsed: { model.isCollapsed($0) }, isRowCollapsed: { model.isCollapsed($0) }))
        if ids.count == 1 {
            ForEach(rows) { menuActions(of: $0) }
        } else {
            ForEach(rows) { row in
                Menu(row.title) { menuActions(of: row) }
            }
        }
    }

    private func menuActions(of row: PanelRow) -> some View {
        ForEach(Array((row.actions ?? []).enumerated()), id: \.offset) { index, action in
            Button(role: action.style == .destructive ? .destructive : nil) {
                runner.perform(action, id: keys.action(row, index), rows: [row.id])
            } label: {
                if let symbol = action.symbol { Label(action.title, systemImage: symbol) } else { Text(action.title) }
            }
            .disabled(action.disabled == true || model.isBusy(keys.action(row, index)))
        }
    }
}

#if os(iOS)
/// A table's group headers stay under its headings, over the rows' own edge: plain.
private struct PanelListStyle: ViewModifier {
    let isTable: Bool

    func body(content: Content) -> some View {
        if isTable { content.listStyle(.plain) } else { content.listStyle(.insetGrouped) }
    }
}
#endif

/// One view whatever `content` is: a `List` walks every row whose number of views it can't tell from its type (#1673).
/// iOS takes a row as it is (its swipe actions).
private struct PanelSingleView<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        #if os(macOS)
        ZStack { content }
        #else
        content
        #endif
    }
}

extension EnvironmentValues {
    /// What the list's width gives its rows, from one measure (no per-row geometry reads).
    @Entry var panelRowRoom = PanelRowRoom(width: 0, geometry: .mac)
}

/// One list row (spec "Row anatomy", "Layout by row width"): [check] [icon] title / subtitle / body [badges]
/// [accessories] [a running or failed action's mark]. One accessibility element; actions as custom actions.
struct PanelRowView: View {
    let row: PanelRow
    let runner: PanelActionRunner
    let selected: Bool
    /// Touch outside edit mode (#1422): the row's tap (`PanelListRules.tap`); nil = the list's selection takes it.
    var onTap: (() -> Void)?
    /// In a section whose rows nest (#1436): the row's depth and disclosure; nil = a flat list, drawn as before.
    var outline: PanelOutlineRow?
    @Environment(\.panelActionKeys) private var keys
    @Environment(\.panelGeometry) private var geometry
    @Environment(\.panelRowRoom) private var room
    @Environment(\.panelProbe) private var probe
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(macOS)
    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.panelDraws) private var drawing

    /// At rest, its icon and texts in one drawing (`PanelDrawn`).
    private func draws(_ layout: PanelGeometry.RowLayout) -> Bool {
        guard drawing, !selected, prominence != .increased, layoutDirection == .leftToRight else { return false }
        return switch layout {
        case .inline: PanelDrawn.draws(row)
        case .stacked: PanelDrawn.draws(stacked: row, depth: outline?.depth ?? 0, in: room, geometry: geometry)
        }
    }
    #endif

    private var model: PanelTabModel { runner.model }

    @ViewBuilder private func views(_ layout: PanelGeometry.RowLayout) -> some View {
        if let icon = row.icon { PanelIconView(icon: icon) }
        switch layout {
        case .inline: inline
        case .stacked: stacked
        }
    }

    var body: some View {
        // swiftlint:disable:next redundant_discardable_let - a view builder takes no Void statement
        let _ = probe?.bodies += 1
        let status = PanelActMarks.rowStatus(row, in: model, keys: keys)
        let layout = room.layout(of: row, depth: outline?.depth ?? 0)
        HStack(alignment: layout == .stacked ? .top : .center, spacing: geometry.rowSpacing) {
            if let outline { PanelRowDisclosure(outline: outline, toggle: toggle) }
            if row.check != nil { PanelRowCheck(row: row, model: model) }
            #if os(macOS)
            if draws(layout) {
                PanelDrawnRow(row: row, layout: layout)
            } else {
                views(layout)
            }
            #else
            views(layout)
            #endif
            if let status { PanelRowStatusMark(status: status).frame(maxHeight: .infinity, alignment: .center) }
        }
        .padding(.vertical, geometry.rowVerticalPadding)
        .frame(minHeight: geometry.rowMinHeight)
        .opacity(row.disabled == true ? 0.5 : 1)
        .contentShape(Rectangle())
        .help(row.title)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(PanelText.rowLabel(row, now: .now))
        .accessibilityValue(PanelText.rowValue(selected: selected, status: status, outline: outline))
        .accessibilityIdentifier(PanelIDs.row(row.id))
        .accessibilityActions { PanelRowActions(row: row, runner: runner, outline: outline, toggle: toggle) }
        .modifier(PanelRowSwipe(row: row, runner: runner))
        .modifier(PanelRowTapping(onTap: onTap))
    }

    private func toggle() {
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { model.toggleCollapsed(row) }
    }

    /// The text column takes what the accessories leave: its lines shorten, never those.
    private var inline: some View {
        HStack(spacing: geometry.rowSpacing) {
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text(row.title).font(.headline).lineLimit(1)
                subtitleLine
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let trailing = row.accessories, !trailing.isEmpty { accessories(trailing).layoutPriority(1) }
        }
    }

    private var stacked: some View {
        let split = PanelListRules.stackedAccessories(row.accessories ?? [])
        return VStack(alignment: .leading, spacing: Spacing.xxs) {
            HStack(alignment: .firstTextBaseline, spacing: geometry.rowSpacing) {
                Text(row.title).font(.headline).lineLimit(1)
                Spacer(minLength: 0)
                if let date = split.date { PanelAccessoryView(accessory: date) }
            }
            if split.rest.isEmpty {
                subtitleLine
            } else {
                // Accessories that leave the subtitle's line less than its least width go under it.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: geometry.rowSpacing) {
                        subtitleLine
                        accessories(split.rest).layoutPriority(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    VStack(alignment: .trailing, spacing: Spacing.xxs) {
                        subtitleLine
                        accessories(split.rest)
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            if let body = row.body, !body.isEmpty { Text(body).font(.body).foregroundStyle(.secondary).lineLimit(4) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Nothing without a subtitle and badges. It shortens and folds to what it gets, asking for `subtitleMinWidth` only.
    @ViewBuilder private var subtitleLine: some View {
        if row.subtitle?.isEmpty == false || row.badges?.isEmpty == false {
            PanelSubtitleLine(subtitle: row.subtitle, badges: row.badges ?? [], badgeWidth: room.badgeWidth)
                .frame(minWidth: 0, idealWidth: geometry.subtitleMinWidth, maxWidth: .infinity, alignment: .leading)
        }
    }

    private func accessories(_ accessories: [PanelAccessory]) -> some View {
        HStack(spacing: geometry.rowSpacing) {
            ForEach(Array(accessories.enumerated()), id: \.offset) { _, accessory in PanelAccessoryView(accessory: accessory) }
        }
    }
}

/// A row's running action, else a failed one (#1488): the row has no buttons to show it.
struct PanelRowStatusMark: View {
    let status: PanelRowStatus

    var body: some View {
        switch status {
        case .busy: ProgressView().controlSize(.mini)
        case .failed(let message): PanelActFailureMark().imageScale(.small).help(message)
        }
    }
}

/// What VoiceOver offers on a row: Expand or Collapse, then its actions.
struct PanelRowActions: View {
    let row: PanelRow
    let runner: PanelActionRunner
    let outline: PanelOutlineRow?
    let toggle: () -> Void
    @Environment(\.panelActionKeys) private var keys

    var body: some View {
        if let outline, outline.disclosure != .none {
            let collapsed = outline.disclosure == .collapsed
            Button(collapsed ? String(localized: "Expand", bundle: #bundle) : String(localized: "Collapse", bundle: #bundle), action: toggle)
        }
        ForEach(Array((row.disabled == true ? [] : row.actions ?? []).enumerated()), id: \.offset) { index, action in
            Button(action.title) { runner.perform(action, id: keys.action(row, index), rows: [row.id]) }
        }
    }
}

/// The indent, then the chevron (a plain button; an empty slot on a leaf so titles line up). The row reads its
/// state and offers Expand/Collapse as actions, so the chevron is hidden from accessibility.
struct PanelRowDisclosure: View {
    let outline: PanelOutlineRow
    let toggle: () -> Void
    @Environment(\.panelGeometry) private var geometry

    var body: some View {
        let slot = max(geometry.disclosureSlot, geometry.minHitTarget)
        HStack(spacing: 0) {
            Color.clear.frame(width: geometry.outlineInset(depth: outline.depth), height: 0)
            if outline.disclosure == .none {
                Color.clear.frame(width: slot, height: 0)
            } else {
                Button(action: toggle) {
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(outline.disclosure == .collapsed ? 0 : 90))
                        .foregroundStyle(.secondary)
                        .frame(width: slot)
                        .frame(minHeight: geometry.minHitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(outline.disclosure == .collapsed ? String(localized: "Expand", bundle: #bundle) : String(localized: "Collapse", bundle: #bundle))
                .accessibilityHidden(true)
            }
        }
        .frame(maxHeight: .infinity, alignment: .center)
    }
}

struct PanelRowCheck: View {
    let row: PanelRow
    let model: PanelTabModel

    var body: some View {
        let failure = model.actFailure(PanelIDs.check(row.id)).map { PanelText.actFailed(row.title, $0) }
        Toggle(isOn: Binding(get: { model.checkValue(row) ?? false }, set: { _ in model.flipCheck(row) })) { EmptyView() }
            .labelsHidden()
            .checkboxToggleStyle()
            .disabled(row.disabled == true)
            .overlay(alignment: .bottomTrailing) {
                if failure != nil { PanelActFailureMark().imageScale(.small).offset(x: Spacing.xs, y: Spacing.xs) }
            }
            .help(failure ?? "")
            .accessibilityLabel(row.title)
            .accessibilityValue(failure ?? "")
            .accessibilityIdentifier(PanelIDs.check(row.id))
    }
}

/// Touch rows: actions as a trailing swipe (a destructive first action never full-swipes) plus the context menu.
private struct PanelRowSwipe: ViewModifier {
    let row: PanelRow
    let runner: PanelActionRunner
    @Environment(\.panelActionKeys) private var keys
    @Environment(\.panelGeometry) private var geometry

    func body(content: Content) -> some View {
        if geometry.rowActions == .swipe, row.disabled != true, let actions = row.actions, !actions.isEmpty {
            content.swipeActions(edge: .trailing, allowsFullSwipe: actions.first?.style != .destructive) {
                ForEach(Array(actions.enumerated()), id: \.offset) { index, action in
                    Button(role: action.style == .destructive ? .destructive : nil) {
                        runner.perform(action, id: keys.action(row, index), rows: [row.id])
                    } label: {
                        if let symbol = action.symbol { Label(action.title, systemImage: symbol) } else { Text(action.title) }
                    }
                }
            }
        } else {
            content
        }
    }
}

/// A touch row's tap (#1422), as a button trait so it reads and activates as one.
struct PanelRowTapping: ViewModifier {
    let onTap: (() -> Void)?

    func body(content: Content) -> some View {
        if let onTap {
            content
                .onTapGesture(perform: onTap)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(.default, onTap)
        } else {
            content
        }
    }
}

/// A list header node: a detail summary strip or a form (an inline add).
struct PanelHeaderNode: View {
    let node: PanelNode
    let runner: PanelActionRunner

    var body: some View {
        switch node {
        case .detail(let detail): PanelDetailContent(detail: detail, runner: runner, summary: true)
        case .form(let form): PanelFormView(form: form, runner: runner, layout: PanelFormRules.layout(inHeader: true))
        default: PanelUnknownPlaceholder()
        }
    }
}
