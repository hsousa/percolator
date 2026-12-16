import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A panel list (spec "List, section, row"): native `List` with the program's sections and rows, this client's
/// selection, and the selected row's detail beside the list (wide) or below it (narrow). Click selects (selection `none`:
/// only to show a detail), double-click or ↵ runs the row's first action, Space toggles its check (no detail) or its
/// detail, ⌘⌫ runs a destructive action through its confirmation.
struct PanelListView: View {
    let list: PanelList
    let runner: PanelActionRunner
    @Environment(\.panelGeometry) private var geometry
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width: CGFloat = 0
    @State private var detailHidden = false

    private var model: PanelTabModel { runner.model }
    private var mode: PanelSelection { list.selection ?? .none }

    var body: some View {
        let rows = PanelListRules.visibleRows(list.sections) { model.isCollapsed($0) }
        let detailRow = detailHidden ? nil : PanelListRules.detailRow(selection: model.selection, in: rows)
        let showsDetail = detailRow.map { $0.detail != nil || model.detailLoad(row: $0.id) != nil || $0.lazyDetail == true } ?? false
        Group {
            if showsDetail, let detailRow {
                if width >= geometry.detailSplitMinWidth {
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
        .listStyle(.inset)
        .environment(\.panelRowWidth, width)
        .contextMenu(forSelectionType: String.self) { ids in
            contextMenu(for: ids)
        } primaryAction: { ids in
            guard ids.count == 1, let id = ids.first, let row = model.row(id), let (action, index) = PanelListRules.primaryAction(of: row) else { return }
            runner.perform(action, id: PanelIDs.action(row.id, index), rows: [row.id])
        }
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
                    Text(emptyText).foregroundStyle(.secondary).selectionDisabled()
                }
                ForEach(section.rows) { row in
                    PanelRowView(row: row, runner: runner, selected: model.selection.contains(row.id))
                        .tag(row.id)
                        .selectionDisabled(row.disabled == true)
                }
            }
        } header: {
            // The id goes on the header only: on the Section it overrides every row's own id.
            sectionHeader(section).accessibilityIdentifier(PanelIDs.section(section.id))
        } footer: {
            if let footer = section.footer, !model.isCollapsed(section) {
                Text(footer).font(.footnote).foregroundStyle(.secondary)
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

    @ViewBuilder private func contextMenu(for ids: Set<String>) -> some View {
        if ids.count == 1, let id = ids.first, let row = model.row(id), row.disabled != true {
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
}

extension EnvironmentValues {
    /// The list's width, so every row picks inline or stacked from one measure (no per-row geometry reads).
    @Entry var panelRowWidth: CGFloat = 0
}

/// One list row (spec "Row anatomy", "Layout by row width"): [check] [icon] title / subtitle / body [badges]
/// [accessories] [actions on hover or when selected]. One accessibility element; actions as custom actions.
struct PanelRowView: View {
    let row: PanelRow
    let runner: PanelActionRunner
    let selected: Bool
    @Environment(\.panelGeometry) private var geometry
    @Environment(\.panelRowWidth) private var width
    @State private var hovering = false

    private var model: PanelTabModel { runner.model }

    var body: some View {
        let layout = PanelListRules.layout(of: row, width: width, geometry: geometry)
        HStack(alignment: layout == .stacked ? .top : .center, spacing: geometry.rowSpacing) {
            if row.check != nil { checkBox }
            if let icon = row.icon { PanelIconView(icon: icon) }
            switch layout {
            case .inline: inline
            case .stacked: stacked
            }
            if showsActions { actionButtons.frame(maxHeight: .infinity, alignment: .center) }
        }
        .padding(.vertical, geometry.rowVerticalPadding)
        .frame(minHeight: geometry.rowMinHeight)
        .opacity(row.disabled == true ? 0.5 : 1)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(row.title)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(PanelText.rowLabel(row, now: .now))
        .accessibilityValue(selected ? String(localized: "Selected", bundle: #bundle) : "")
        .accessibilityIdentifier(PanelIDs.row(row.id))
        .accessibilityActions {
            ForEach(Array((row.disabled == true ? [] : row.actions ?? []).enumerated()), id: \.offset) { index, action in
                Button(action.title) { runner.perform(action, id: PanelIDs.action(row.id, index), rows: [row.id]) }
            }
        }
        .modifier(PanelRowSwipe(row: row, runner: runner))
    }

    private var showsActions: Bool {
        geometry.rowActions == .hover && row.disabled != true && !(row.actions ?? []).isEmpty
            && (hovering || selected || (row.actions ?? []).indices.contains { model.isBusy(PanelIDs.action(row.id, $0)) })
    }

    private var checkBox: some View {
        Toggle(isOn: Binding(get: { model.checkValue(row) ?? false }, set: { _ in model.flipCheck(row) })) { EmptyView() }
            .labelsHidden()
            .checkboxToggleStyle()
            .disabled(row.disabled == true)
            .accessibilityLabel(row.title)
            .accessibilityIdentifier(PanelIDs.check(row.id))
    }

    private var inline: some View {
        HStack(spacing: geometry.rowSpacing) {
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text(row.title).font(.headline).lineLimit(1).layoutPriority(3)
                if let subtitle = row.subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
            }
            .layoutPriority(3)
            Spacer(minLength: geometry.rowSpacing)
            if let badges = row.badges, !badges.isEmpty { PanelBadges(badges: badges).layoutPriority(1) }
            accessories(row.accessories ?? []).layoutPriority(2)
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
                HStack(spacing: geometry.rowSpacing) {
                    if let badges = row.badges, !badges.isEmpty { PanelBadges(badges: badges) }
                    accessories(split.rest)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func accessories(_ accessories: [PanelAccessory]) -> some View {
        HStack(spacing: geometry.rowSpacing) {
            ForEach(Array(accessories.enumerated()), id: \.offset) { _, accessory in PanelAccessoryView(accessory: accessory) }
        }
    }

    private var actionButtons: some View {
        HStack(spacing: Spacing.xs) {
            ForEach(Array((row.actions ?? []).enumerated()), id: \.offset) { index, action in
                PanelActionButton(action: action, id: PanelIDs.action(row.id, index), rows: [row.id], iconOnly: true, runner: runner)
                    .buttonStyle(.borderless)
            }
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
