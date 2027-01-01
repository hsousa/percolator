import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A panel's toolbar (spec "Toolbar"): leading controls in order, those after a spacer (#1494) and the primary button
/// trailing; controls that don't fit
/// fold into a trailing "…" menu from the end (search, primary and prominent pickers last: `PanelToolbarFold.steps`). Values reach the daemon through the model
/// (search debounced). Buttons act on a multi selection ("Label 3").
struct PanelToolbarView: View {
    let items: [PanelToolbarItem]
    let runner: PanelActionRunner
    /// The rows toolbar buttons act on (a multi list's selection), nil otherwise.
    let selectedRows: [String]?
    /// iPhone (#1422): only these items draw here (segmented, prominent pickers, placeholders); the rest are the navigation bar's.
    var compactInline: [Int]?
    @Environment(\.panelGeometry) private var geometry

    var body: some View {
        Group {
            if let compactInline {
                HStack(spacing: geometry.toolbarSpacing) {
                    ForEach(compactInline, id: \.self) { index in control(at: index, iconOnly: true, isTight: true) }
                }
                .frame(maxWidth: .infinity)
            } else {
                ViewThatFits(in: .horizontal) {
                    bar(folding: 0, iconOnly: false)
                    ForEach(PanelToolbarFold.steps(items), id: \.self) { step in
                        bar(folding: step.folded, iconOnly: true, isTight: step.isTight)
                    }
                }
            }
        }
        .padding(geometry.toolbarPadding)
    }

    private func bar(folding folded: Int, iconOnly: Bool, isTight: Bool = false) -> some View {
        let layout = PanelToolbarFold.layout(items, folding: folded)
        return HStack(spacing: geometry.toolbarSpacing) {
            ForEach(layout.leading, id: \.self) { index in control(at: index, iconOnly: iconOnly, isTight: isTight) }
            Spacer(minLength: 0)
            ForEach(layout.trailing, id: \.self) { index in control(at: index, iconOnly: iconOnly, isTight: isTight) }
            if !layout.menu.isEmpty {
                let active = activeFilters(layout.menu)
                Menu {
                    ForEach(layout.menu, id: \.self) { index in menuEntry(at: index) }
                } label: {
                    Image(systemName: active > 0 ? "ellipsis.circle.fill" : "ellipsis.circle")
                }
                .menuIndicator(.hidden)
                .fixedSize()
                .help(String(localized: "More", bundle: #bundle))
                .accessibilityLabel(String(localized: "More", bundle: #bundle))
                .accessibilityValue(PanelText.activeFilters(active))
                .accessibilityIdentifier("panel-toolbar-more")
            }
            ForEach(layout.primary, id: \.self) { index in control(at: index, iconOnly: false) }
        }
    }

    private var multi: Bool { selectedRows != nil }

    /// The active filters of the menus folded into "…".
    private func activeFilters(_ indices: [Int]) -> Int {
        indices.reduce(0) { count, index in
            if case .menu(let menu) = items[index] { count + runner.model.activeFilters(in: menu) } else { count }
        }
    }

    @ViewBuilder private func control(at index: Int, iconOnly: Bool, isTight: Bool = false) -> some View {
        switch items[index] {
        case .segmented(let choice):
            Picker(choice.title ?? "", selection: runner.model.binding(choice)) {
                ForEach(choice.options, id: \.value) { option in PanelOptionLabel(option: option).tag(option.value) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier(PanelIDs.toolbar(choice.id))
        case .picker(let choice) where choice.prominent == true || PanelOptionList.needed(for: choice):
            PanelPickerMenu(choice: choice, model: runner.model, isTight: isTight && choice.prominent == true)
        case .picker(let choice):
            Picker(choice.title ?? "", selection: runner.model.binding(choice)) {
                ForEach(choice.options, id: \.value) { option in PanelOptionLabel(option: option).tag(option.value) }
            }
            .pickerStyle(.menu)
            // The value says what it is (#1493); the title stays the accessibility label.
            .labelsHidden()
            .fixedSize()
            .help(choice.title ?? "")
            .accessibilityIdentifier(PanelIDs.toolbar(choice.id))
        case .search(let search):
            PanelSearchField(search: search, model: runner.model)
        case .toggle(let toggle):
            Toggle(isOn: runner.model.binding(toggle)) {
                if let symbol = toggle.symbol {
                    Label(toggle.title, systemImage: symbol).labelStyle(iconOnly ? AnyLabelStyle(.iconOnly) : AnyLabelStyle(.titleAndIcon))
                } else {
                    Text(toggle.title)
                }
            }
            .toggleStyle(.button)
            .fixedSize()
            .help(toggle.title)
            .accessibilityIdentifier(PanelIDs.toolbar(toggle.id))
        case .button(let action):
            let id = PanelIDs.toolbarItem(action, at: index)
            PanelActionButton(
                action: action, id: id, rows: selectedRows,
                title: PanelText.toolbarTitle(action.title, selected: selectedRows?.count ?? 0, multi: multi),
                iconOnly: iconOnly, runner: runner)
            .fixedSize()
        case .menu(let menu):
            PanelToolbarMenuButton(menu: menu, selectedRows: selectedRows, runner: runner)
        case .spacer:
            EmptyView()
        case .unknown:
            PanelUnknownMark()
        }
    }

    private func menuEntry(at index: Int) -> some View {
        PanelToolbarMenuEntry(item: items[index], index: index, selectedRows: selectedRows, runner: runner)
    }
}

/// The toolbar's search field: ⌘F focuses it, Esc clears it, then leaves it (spec "Keyboard").
struct PanelSearchField: View {
    let search: PanelSearch
    let model: PanelTabModel
    #if !os(macOS)
    @FocusState private var focused: Bool
    #endif
    @Environment(\.panelGeometry) private var geometry

    var body: some View {
        field.frame(minWidth: geometry.searchMinWidth, maxWidth: geometry.searchMaxWidth)
    }

    // ⌘F reaches here only through the app's Search Panel command, live while this tab has focus.
    #if os(macOS)
    private var field: some View {
        PanelSearchNSField(
            placeholder: placeholder, text: value, accessibilityID: PanelIDs.toolbar(search.id), focusRequests: model.searchFocusRequests,
            onEdit: { model.setValue(.string($0), for: search.id, debounced: true) }, onClear: clear)
    }
    #else
    private var field: some View {
        HStack(spacing: Spacing.xs) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(placeholder, text: Binding(get: { value }, set: { model.setValue(.string($0), for: search.id, debounced: true) }))
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onKeyPress(.escape) {
                    if value.isEmpty { focused = false } else { clear() }
                    return .handled
                }
                .accessibilityIdentifier(PanelIDs.toolbar(search.id))
        }
        .onChange(of: model.searchFocusRequests) { focused = true }
    }
    #endif

    private var placeholder: String { search.placeholder ?? String(localized: "Search", bundle: #bundle) }
    private var value: String { model.value(of: search.id)?.stringValue ?? "" }

    private func clear() { model.setValue(.string(""), for: search.id, debounced: false) }
}

/// A type-erased label style (toolbar toggles switch between icon-only and title).
struct AnyLabelStyle: LabelStyle {
    private let make: (Configuration) -> AnyView

    init(_ style: some LabelStyle) { make = { AnyView(style.makeBody(configuration: $0)) } }

    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}
