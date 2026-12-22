import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A panel's toolbar (spec "Toolbar"): leading controls in order, those after a spacer (#1494) and the primary button
/// trailing; controls that don't fit
/// fold into a trailing "…" menu from the end (search and primary last). Values reach the daemon through the model
/// (search debounced). Buttons act on a multi selection ("Label 3").
struct PanelToolbarView: View {
    let items: [PanelToolbarItem]
    let runner: PanelActionRunner
    /// The rows toolbar buttons act on (a multi list's selection), nil otherwise.
    let selectedRows: [String]?
    /// iPhone (#1422): only these items draw here (segmented, placeholders); the rest are the navigation bar's.
    var compactInline: [Int]?
    /// A run the person caused is going (#1487): the trailing slot (always reserved, so the bar never refolds) spins.
    let running: Bool
    @Environment(\.panelGeometry) private var geometry

    var body: some View {
        Group {
            if let compactInline {
                HStack(spacing: geometry.toolbarSpacing) {
                    ForEach(compactInline, id: \.self) { index in control(at: index, iconOnly: true) }
                    PanelRunSlot(running: running)
                }
                .frame(maxWidth: .infinity)
            } else {
                ViewThatFits(in: .horizontal) {
                    bar(folding: 0, iconOnly: false)
                    ForEach(0...items.count, id: \.self) { folded in
                        bar(folding: folded, iconOnly: true)
                    }
                }
            }
        }
        .padding(geometry.toolbarPadding)
    }

    private func bar(folding folded: Int, iconOnly: Bool) -> some View {
        let layout = PanelToolbarFold.layout(items, folding: folded)
        return HStack(spacing: geometry.toolbarSpacing) {
            ForEach(layout.leading, id: \.self) { index in control(at: index, iconOnly: iconOnly) }
            Spacer(minLength: 0)
            ForEach(layout.trailing, id: \.self) { index in control(at: index, iconOnly: iconOnly) }
            if !layout.menu.isEmpty {
                Menu {
                    ForEach(layout.menu, id: \.self) { index in menuEntry(at: index) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuIndicator(.hidden)
                .fixedSize()
                .help(String(localized: "More", bundle: #bundle))
                .accessibilityLabel(String(localized: "More", bundle: #bundle))
                .accessibilityIdentifier("panel-toolbar-more")
            }
            ForEach(layout.primary, id: \.self) { index in control(at: index, iconOnly: false) }
            PanelRunSlot(running: running)
        }
    }

    private var multi: Bool { selectedRows != nil }

    @ViewBuilder private func control(at index: Int, iconOnly: Bool) -> some View {
        switch items[index] {
        case .segmented(let choice):
            Picker(choice.title ?? "", selection: stringBinding(choice.id)) {
                ForEach(choice.options, id: \.value) { option in optionLabel(option).tag(option.value) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier(PanelIDs.toolbar(choice.id))
        case .picker(let choice):
            Picker(choice.title ?? "", selection: stringBinding(choice.id)) {
                ForEach(choice.options, id: \.value) { option in optionLabel(option).tag(option.value) }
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
            Toggle(isOn: boolBinding(toggle.id)) {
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
        case .spacer:
            EmptyView()
        case .unknown:
            PanelUnknownMark()
        }
    }

    private func menuEntry(at index: Int) -> some View {
        PanelToolbarMenuEntry(item: items[index], index: index, selectedRows: selectedRows, runner: runner)
    }

    @ViewBuilder private func optionLabel(_ option: PanelOption) -> some View {
        if let symbol = option.symbol { Label(option.title, systemImage: symbol) } else { Text(option.title) }
    }

    private func stringBinding(_ id: String) -> Binding<String> {
        Binding(
            get: { runner.model.value(of: id)?.stringValue ?? "" },
            set: { runner.model.setValue(.string($0), for: id, debounced: false) })
    }

    private func boolBinding(_ id: String) -> Binding<Bool> {
        Binding(
            get: { runner.model.value(of: id)?.boolValue ?? false },
            set: { runner.model.setValue(.bool($0), for: id, debounced: false) })
    }
}

/// The toolbar's trailing slot for `PanelRunSpinner`, reserved whether or not it spins.
struct PanelRunSlot: View {
    let running: Bool
    @Environment(\.panelGeometry) private var geometry

    var body: some View {
        ZStack {
            if running { PanelRunSpinner() }
        }
        .frame(width: geometry.iconSlot, height: geometry.iconSlot)
    }
}

/// A run the person caused is going (#1487): a small spinner after `PanelRunIndicator.delay`.
struct PanelRunSpinner: View {
    var body: some View {
        DelayedProgressView(delay: PanelRunIndicator.delay)
            .controlSize(.small)
            .help(String(localized: "Updating…", bundle: #bundle))
            .accessibilityLabel(String(localized: "Updating", bundle: #bundle))
            .accessibilityIdentifier(PanelRunIndicator.id)
    }
}

/// The toolbar's search field: ⌘F focuses it, Esc clears it, then leaves it (spec "Keyboard").
struct PanelSearchField: View {
    let search: PanelSearch
    let model: PanelTabModel
    @FocusState private var focused: Bool
    @Environment(\.panelGeometry) private var geometry

    var body: some View {
        HStack(spacing: Spacing.xs) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(search.placeholder ?? String(localized: "Search", bundle: #bundle), text: text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onKeyPress(.escape) {
                    if !(model.value(of: search.id)?.stringValue ?? "").isEmpty {
                        model.setValue(.string(""), for: search.id, debounced: false)
                    } else {
                        focused = false
                    }
                    return .handled
                }
                .accessibilityIdentifier(PanelIDs.toolbar(search.id))
        }
        .frame(minWidth: geometry.searchMinWidth, maxWidth: geometry.searchMaxWidth)
        // ⌘F reaches here only through the app's Search Panel command, live while this tab has focus.
        .onChange(of: model.searchFocusRequests) { focused = true }
    }

    private var text: Binding<String> {
        Binding(
            get: { model.value(of: search.id)?.stringValue ?? "" },
            set: { model.setValue(.string($0), for: search.id, debounced: true) })
    }
}

/// A type-erased label style (toolbar toggles switch between icon-only and title).
struct AnyLabelStyle: LabelStyle {
    private let make: (Configuration) -> AnyView

    init(_ style: some LabelStyle) { make = { AnyView(style.makeBody(configuration: $0)) } }

    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}
