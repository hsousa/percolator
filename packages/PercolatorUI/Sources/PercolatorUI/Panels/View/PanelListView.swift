import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A panel list (spec "List, section, row"): native `List` with the program's sections and rows, this client's
/// selection, and the selected row's detail beside the list (wide) or below it (narrow). Click selects (selection `none`:
/// only to show a detail), double-click or ↵ runs the row's first action, Space toggles its check (no detail) or its
/// detail, ⌘⌫ runs a destructive action through its confirmation. Touch (#1422): a tap follows `PanelListRules.tap`
/// (narrow: the detail pushed in the list's place, else the first action), edit mode (Select) selects.
struct PanelListView: View {
    let list: PanelList
    let runner: PanelActionRunner
    @Environment(\.panelGeometry) private var geometry
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width: CGFloat = 0
    @State private var detailHidden = false
    /// The row a pushed detail's Back returns to: the rebuilt list scrolls to it once.
    @State private var returnTo: String?

    private var model: PanelTabModel { runner.model }
    private var mode: PanelSelection { list.selection ?? .none }

    var body: some View {
        let rows = PanelListRules.visibleRows(list.sections, isCollapsed: { model.isCollapsed($0) }, isRowCollapsed: { model.isCollapsed($0) })
        let detailRow = detailHidden ? nil : PanelListRules.detailRow(selection: model.selection, in: rows)
        let showsDetail = detailRow.map { $0.detail != nil || model.detailLoad(row: $0.id) != nil || $0.lazyDetail == true } ?? false
        let placement = PanelListRules.detailPlacement(width: width, geometry: geometry)
        Group {
            if placement == .pushed {
                // The detail in the list's place (a hidden iOS List keeps its cells in the accessibility tree); Back
                // scrolls the list back to the row it came from.
                if showsDetail, !runner.selecting, let detailRow {
                    PanelPushedDetail(row: detailRow, back: back) { detail(for: detailRow) }
                        .transition(.move(edge: .trailing))
                } else {
                    listBody(rows)
                }
            } else if showsDetail, let detailRow {
                if placement == .beside {
                    HStack(spacing: 0) {
                        listBody(rows).frame(minWidth: geometry.inlineRowMinWidth)
                        Divider()
                        detail(for: detailRow).frame(maxWidth: .infinity)
                    }
                } else {
                    VStack(spacing: 0) {
                        listBody(rows)
                        Divider()
                        detail(for: detailRow).frame(maxHeight: .infinity)
                    }
                }
            } else {
                listBody(rows)
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: showsDetail)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onChange(of: model.selection) { detailHidden = false }
    }

    /// A pushed detail's Back: the selection clears, the list shows, scrolled to that row.
    private func back() {
        returnTo = model.selection.first
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { model.select([]) }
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
        switch PanelListRules.tap(on: row, placement: PanelListRules.detailPlacement(width: width, geometry: geometry)) {
        case .select:
            withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { model.select([row.id]) }
        case .run(let index):
            guard let action = row.actions?[index] else { return }
            runner.perform(action, id: PanelIDs.action(row.id, index), rows: [row.id])
        case .none:
            break
        }
    }

    @ViewBuilder private func detail(for row: PanelRow) -> some View {
        if let node = row.detail {
            PanelDetailNode(node: node, runner: runner)
        } else if case .failed(let message)? = model.detailLoad(row: row.id) {
            PanelErrorContent(title: String(localized: "Couldn't load the detail", bundle: #bundle), message: message) {
                model.retryDetail(row: row.id)
            }
        } else {
            PanelLoadingContent()
        }
    }

    private func listBody(_ rows: [PanelRow]) -> some View {
        ScrollViewReader { proxy in
            list(rows).onAppear {
                guard let id = returnTo else { return }
                returnTo = nil
                proxy.scrollTo(id, anchor: .center)
            }
        }
    }

    private func list(_ rows: [PanelRow]) -> some View {
        List(selection: selection) {
            ForEach(Array((list.header ?? []).prefix(2).enumerated()), id: \.offset) { index, node in
                PanelHeaderNode(node: node, runner: runner)
                    .accessibilityIdentifier(PanelIDs.header(index))
                                        .selectionDisabled()
            }
            ForEach(list.sections) { section in
                if !section.rows.isEmpty || section.emptyText != nil {
                    sectionView(section)
                }
            }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        #else
        .listStyle(.inset)
        #endif
        .environment(\.panelRowWidth, width)
        // Touch rows take their tap themselves (`PanelRowView.onTap`): iOS doesn't run this primary action on a tap
        // outside edit mode.
        .contextMenu(
            forSelectionType: String.self, menu: { ids in contextMenu(for: ids) },
            primaryAction: geometry.rowActions == .swipe ? nil : { ids in primaryAction(ids) })
        #if os(iOS)
        // Touch multi-selection (#1422): taps select only in edit mode (Select in the ⋯ menu).
        .environment(\.editMode, .constant(runner.selecting ? .active : .inactive))
        #endif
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

    private func sectionView(_ section: PanelSection) -> some View {
        Section {
            if !model.isCollapsed(section) {
                if section.rows.isEmpty, let emptyText = section.emptyText {
                    Text(emptyText).foregroundStyle(.secondary).selectionDisabled()                }
                let nests = PanelListRules.nests(section.rows)
                ForEach(PanelListRules.outline(section.rows) { model.isCollapsed($0) }) { item in
                    let row = item.row
                    PanelRowView(
                        row: row, runner: runner, selected: model.selection.contains(row.id),
                        onTap: geometry.rowActions == .swipe && !runner.selecting ? { primaryAction([row.id]) } : nil,
                        outline: nests ? item : nil)
                        .tag(row.id)
                        .selectionDisabled(row.disabled == true)
                }
            }
        } header: {
            // The id goes on the header only: on the Section it overrides every row's own id.
            sectionHeader(section).accessibilityIdentifier(PanelIDs.section(section.id))        } footer: {
            if let footer = section.footer, !model.isCollapsed(section) {
                Text(footer).font(.footnote).foregroundStyle(.secondary)            }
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
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) {
            switch move {
            case .expand(let id): model.row(id).map { model.setCollapsed($0, false) }
            case .collapse(let id): model.row(id).map { model.setCollapsed($0, true) }
            case .select(let id): model.select([id])
            }
        }
        return .handled
    }

    /// Single: the clicked row only; none: the clicked row too, only to show its detail; multi: as the list gives it.
    private var selection: Binding<Set<String>> {
        Binding(
            get: { model.selection },
            set: { new in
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
                runner.perform(action, id: PanelIDs.action(row.id, index), rows: [row.id])
            } label: {
                if let symbol = action.symbol { Label(action.title, systemImage: symbol) } else { Text(action.title) }
            }
            .disabled(action.disabled == true || model.isBusy(PanelIDs.action(row.id, index)))
        }
    }
}

extension EnvironmentValues {
    /// The list's width, so every row picks inline or stacked from one measure (no per-row geometry reads).
    @Entry var panelRowWidth: CGFloat = 0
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
    @Environment(\.panelGeometry) private var geometry
    @Environment(\.panelRowWidth) private var width
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var model: PanelTabModel { runner.model }

    var body: some View {
        let status = PanelActMarks.rowStatus(row, in: model)
        let layout = PanelListRules.layout(of: row, width: width, depth: outline?.depth ?? 0, geometry: geometry)
        HStack(alignment: layout == .stacked ? .top : .center, spacing: geometry.rowSpacing) {
            if let outline { disclosure(outline) }
            if row.check != nil { checkBox }
            if let icon = row.icon { PanelIconView(icon: icon) }
            switch layout {
            case .inline: inline
            case .stacked: stacked
            }
            if let status { statusMark(status).frame(maxHeight: .infinity, alignment: .center) }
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
        .accessibilityActions {
            if let outline, outline.disclosure != .none {
                let collapsed = outline.disclosure == .collapsed
                Button(collapsed ? String(localized: "Expand", bundle: #bundle) : String(localized: "Collapse", bundle: #bundle)) {
                    toggle()
                }
            }
            ForEach(Array((row.disabled == true ? [] : row.actions ?? []).enumerated()), id: \.offset) { index, action in
                Button(action.title) { runner.perform(action, id: PanelIDs.action(row.id, index), rows: [row.id]) }
            }
        }
        .modifier(PanelRowSwipe(row: row, runner: runner))
        .modifier(PanelRowTapping(onTap: onTap))
    }

    /// A running action, else a failed one (#1488): the row has no buttons to show it.
    @ViewBuilder private func statusMark(_ status: PanelRowStatus) -> some View {
        switch status {
        case .busy: ProgressView().controlSize(.mini)
        case .failed(let message): PanelActFailureMark().imageScale(.small).help(message)
        }
    }

    private func toggle() {
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { model.toggleCollapsed(row) }
    }

    /// The indent, then the chevron (a plain button; an empty slot on a leaf so titles line up). The row reads its
    /// state and offers Expand/Collapse as actions, so the chevron is hidden from accessibility.
    private func disclosure(_ outline: PanelOutlineRow) -> some View {
        let slot = max(geometry.disclosureSlot, geometry.minHitTarget)
        return HStack(spacing: 0) {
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

    private var checkBox: some View {
        let failure = model.actFailure(PanelIDs.check(row.id)).map { PanelText.actFailed(row.title, $0) }
        return Toggle(isOn: Binding(get: { model.checkValue(row) ?? false }, set: { _ in model.flipCheck(row) })) { EmptyView() }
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

    /// Badges beside the title while they, the whole title and the accessories fit, else under the subtitle, wrapping.
    @ViewBuilder private var inline: some View {
        if let badges = row.badges, !badges.isEmpty {
            ViewThatFits(in: .horizontal) {
                inlineLine(beside: badges, below: [])
                inlineLine(beside: [], below: badges)
            }
        } else {
            inlineLine(beside: [], below: [])
        }
    }

    /// The text column takes what badges and accessories leave: its lines truncate, never those.
    private func inlineLine(beside: [PanelBadge], below: [PanelBadge]) -> some View {
        HStack(spacing: geometry.rowSpacing) {
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text(row.title).font(.headline).lineLimit(1)
                // No say in what fits: the subtitle truncates and the badges wrap.
                Group {
                    if let subtitle = row.subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                    if !below.isEmpty { PanelBadges(badges: below, wraps: true) }
                }
                .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !beside.isEmpty { PanelBadges(badges: beside).fixedSize().layoutPriority(1) }
            accessories(row.accessories ?? []).layoutPriority(1)
        }
    }

    private var stacked: some View {
        let split = PanelListRules.stackedAccessories(row.accessories ?? [])
        let titleLines = geometry.rowActions == .swipe ? 2 : 1
        return VStack(alignment: .leading, spacing: Spacing.xxs) {
            HStack(alignment: .firstTextBaseline, spacing: geometry.rowSpacing) {
                Text(row.title).font(.headline).lineLimit(titleLines)
                Spacer(minLength: 0)
                if let date = split.date { PanelAccessoryView(accessory: date) }
            }
            if let subtitle = row.subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
            if let body = row.body, !body.isEmpty { Text(body).font(.body).foregroundStyle(.secondary).lineLimit(4) }
            if !(row.badges ?? []).isEmpty || !split.rest.isEmpty {
                stackedLine(badges: row.badges ?? [], accessories: split.rest)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Badges then accessories on one line when all fit whole, else badges (wrapping) over the accessories.
    @ViewBuilder private func stackedLine(badges: [PanelBadge], accessories rest: [PanelAccessory]) -> some View {
        if badges.isEmpty {
            accessories(rest)
        } else if rest.isEmpty {
            PanelBadges(badges: badges, wraps: true)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: geometry.rowSpacing) {
                    PanelBadges(badges: badges)
                    accessories(rest)
                }
                VStack(alignment: .leading, spacing: Spacing.xxs) {
                    PanelBadges(badges: badges, wraps: true)
                    accessories(rest)
                }
            }
        }
    }

    private func accessories(_ accessories: [PanelAccessory]) -> some View {
        HStack(spacing: geometry.rowSpacing) {
            ForEach(Array(accessories.enumerated()), id: \.offset) { _, accessory in PanelAccessoryView(accessory: accessory) }
        }
    }
}

/// Touch rows: actions as a trailing swipe (a destructive first action never full-swipes) plus the context menu.
private struct PanelRowSwipe: ViewModifier {
    let row: PanelRow
    let runner: PanelActionRunner
    @Environment(\.panelGeometry) private var geometry

    func body(content: Content) -> some View {
        if geometry.rowActions == .swipe, row.disabled != true, let actions = row.actions, !actions.isEmpty {
            content.swipeActions(edge: .trailing, allowsFullSwipe: actions.first?.style != .destructive) {
                ForEach(Array(actions.enumerated()), id: \.offset) { index, action in
                    Button(role: action.style == .destructive ? .destructive : nil) {
                        runner.perform(action, id: PanelIDs.action(row.id, index), rows: [row.id])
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
private struct PanelRowTapping: ViewModifier {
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
