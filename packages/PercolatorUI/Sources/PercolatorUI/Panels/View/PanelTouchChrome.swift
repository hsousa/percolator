import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Where a panel tab's chrome goes (#1422): the Mac draws it all in the panel; iOS publishes the panel's menu (and on
/// iPhone the toolbar's search, primary button and other controls) to its pane's navigation bar.
public enum PanelChrome: Equatable, Sendable {
    case inline
    case navigationBar
}

/// Everything the published pane bar shows, so it's re-taken only when that changes (`PaneBarContent`).
private struct PanelPaneBarKey: Equatable {
    var items: [PanelToolbarItem]
    var compact: PanelCompactToolbar?
    var values: [String: JSONValue]
    var busy: [String]
    var selected: Int
    var multi: Bool
    var selecting: Bool
    var canRefresh: Bool
    var canConfigure: Bool
}

/// Publishes a panel tab's navigation-bar controls on iOS (#1422, spec "Toolbar" iPhone): the compact toolbar's primary
/// button, then ⋯ with its other controls, Select/Done for a multi-selection list, Refresh and Settings (#1568). Ids as the in-panel
/// bar's (`panel-toolbar-…`), ⋯ `panel-more`; items inside the system menu have none (tests by title).
struct PanelPaneBarChrome: ViewModifier {
    let enabled: Bool
    let tree: PanelTree?
    let compact: Bool
    let runner: PanelActionRunner
    let configure: (@MainActor @Sendable (PanelTabKey) -> Void)?

    private var model: PanelTabModel { runner.model }

    func body(content: Content) -> some View {
        if enabled {
            let items = tree?.toolbar ?? []
            let layout = compact ? PanelToolbarFold.compact(items) : nil
            let multi = Self.isMulti(tree)
            let all = tree?.toolbarItems ?? []
            let ids = all.compactMap(Self.valueID)
            let key = PanelPaneBarKey(
                items: items, compact: layout,
                // A program may repeat an id: the first wins, never a trap.
                values: Dictionary(ids.compactMap { id in model.value(of: id).map { (id, $0) } }, uniquingKeysWith: { first, _ in first }),
                busy: Self.buttonIDs(items).filter(model.isBusy),
                selected: model.selection.count, multi: multi, selecting: runner.selecting, canRefresh: model.canRefresh, canConfigure: configure != nil)
            content.paneBar(id: ObjectIdentifier(model), key: key) {
                PanelPaneBar(items: items, layout: layout, multi: multi, runner: runner, configure: configure)
            }
        } else {
            content
        }
    }

    static func isMulti(_ tree: PanelTree?) -> Bool {
        guard case .list(let list)? = tree?.body else { return false }
        return list.selection == .multi
    }

    private static func valueID(_ item: PanelToolbarItem) -> String? {
        switch item {
        case .segmented(let choice), .picker(let choice): choice.id
        case .toggle(let toggle): toggle.id
        case .search, .button, .spacer, .menu, .unknown: nil
        }
    }

    private static func buttonIDs(_ items: [PanelToolbarItem], menu: String? = nil) -> [String] {
        items.indices.flatMap { index -> [String] in
            switch items[index] {
            case .button(let action): [PanelIDs.toolbarItem(action, at: index, menu: menu)]
            case .menu(let held): buttonIDs(held.items, menu: held.id)
            default: []
            }
        }
    }
}

private struct PanelPaneBar: View {
    let items: [PanelToolbarItem]
    let layout: PanelCompactToolbar?
    let multi: Bool
    let runner: PanelActionRunner
    let configure: (@MainActor @Sendable (PanelTabKey) -> Void)?

    private var model: PanelTabModel { runner.model }
    private var selectedRows: [String]? { multi ? model.selection.sorted() : nil }

    var body: some View {
        GlassEffectContainer(spacing: Spacing.s) {
            HStack(spacing: Spacing.s) {
                if runner.selecting {
                    PaneBarGroup {
                        Button(String(localized: "Done", bundle: #bundle)) { runner.endSelecting() }
                            .buttonStyle(.plain)
                            .fontWeight(.semibold)
                            .padding(.horizontal, Spacing.m)
                            .frame(minWidth: PaneBarMetrics.control, minHeight: PaneBarMetrics.control)
                            .accessibilityIdentifier("panel-select-done")
                    }
                } else if let index = layout?.primary, case .button(let action) = items[index] {
                    PaneBarGroup { primary(action, at: index) }
                }
                PaneBarGroup {
                    if let index = layout?.filter, case .menu(let menu) = items[index] {
                        PanelPaneBarMenuButton(menu: menu, selectedRows: selectedRows, runner: runner)
                    }
                    PaneBarMenu {
                        // While selecting Done holds the primary's place: the primary leads ⋯ (acting on the selection).
                        let entries = (runner.selecting ? [layout?.primary].compactMap(\.self) : []) + (layout?.menu ?? [])
                        if !entries.isEmpty {
                            Section {
                                ForEach(entries, id: \.self) { index in
                                    PanelToolbarMenuEntry(item: items[index], index: index, selectedRows: selectedRows, runner: runner)
                                }
                            }
                        }
                        Section {
                            if multi && !runner.selecting {
                                Button(String(localized: "Select", bundle: #bundle), systemImage: "checkmark.circle") {
                                    runner.startSelecting()
                                }
                            }
                            if model.canRefresh {
                                Button(String(localized: "Refresh", bundle: #bundle), systemImage: "arrow.clockwise") { model.refresh() }
                            }
                            if let configure {
                                Button(String(localized: "Settings", bundle: #bundle), systemImage: "gearshape") { configure(model.key) }
                            }
                        }
                    }
                    .help(String(localized: "More", bundle: #bundle))
                    .accessibilityLabel(String(localized: "More", bundle: #bundle))
                    .accessibilityIdentifier("panel-more")
                }
            }
        }
    }

    @ViewBuilder private func primary(_ action: PanelAction, at index: Int) -> some View {
        let id = PanelIDs.toolbarItem(action, at: index)
        let title = PanelText.toolbarTitle(action.title, selected: selectedRows?.count ?? 0, multi: multi)
        let busy = model.isBusy(id)
        Button {
            runner.perform(action, id: id, rows: selectedRows)
        } label: {
            if busy {
                ProgressView().frame(width: PaneBarMetrics.control, height: PaneBarMetrics.control)
            } else if let symbol = action.symbol {
                PaneBarIcon(systemImage: symbol)
            } else {
                Text(title).fontWeight(.semibold).lineLimit(1)
                    .padding(.horizontal, Spacing.m)
                    .frame(minWidth: PaneBarMetrics.control, minHeight: PaneBarMetrics.control)
            }
        }
        .buttonStyle(.plain)
        .disabled(action.disabled == true)
        .allowsHitTesting(!busy)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }
}

/// A toolbar item as a menu entry: the narrow bar's "…" (Mac) and the navigation bar's ⋯ (iPhone). A button acting on
/// a multi-selection ends edit mode (the rows it acts on are taken first).
struct PanelToolbarMenuEntry: View {
    let item: PanelToolbarItem
    let index: Int
    /// The toolbar menu that holds it.
    var menu: String?
    let selectedRows: [String]?
    let runner: PanelActionRunner

    var body: some View {
        switch item {
        case .menu(let menu):
            Menu(PanelText.menuTitle(menu.title, active: runner.model.activeFilters(in: menu))) {
                PanelToolbarMenuContent(menu: menu, selectedRows: selectedRows, runner: runner)
            }
        case .picker(let choice) where PanelOptionList.needed(for: choice):
            // Untitled, its options list in place, as any picker's (#1493).
            if let title = choice.title, !title.isEmpty {
                Menu(title) { PanelOptionList(choice: choice, model: runner.model) }
            } else {
                PanelOptionList(choice: choice, model: runner.model)
            }
        case .picker(let choice) where choice.title?.isEmpty == false:
            // A submenu named by the title (#1493): iOS drops an inline picker's title.
            picker(choice).pickerStyle(.menu)
        case .segmented(let choice), .picker(let choice):
            picker(choice).pickerStyle(.inline)
        case .search(let search):
            Button(String(localized: "Search", bundle: #bundle)) {}
                .disabled(true)
                .help(search.placeholder ?? "")
        case .toggle(let toggle):
            Toggle(toggle.title, isOn: runner.model.binding(toggle))
        case .button(let action):
            let id = PanelIDs.toolbarItem(action, at: index, menu: menu)
            Button(PanelText.toolbarTitle(action.title, selected: selectedRows?.count ?? 0, multi: selectedRows != nil)) {
                runner.perform(action, id: id, rows: selectedRows)
                if selectedRows != nil, runner.selecting { runner.endSelecting() }
            }
            .disabled(action.disabled == true || runner.model.isBusy(id))
        case .spacer, .unknown:
            EmptyView()
        }
    }

    private func picker(_ choice: PanelChoice) -> some View {
        Picker(choice.title ?? "", selection: runner.model.binding(choice)) {
            ForEach(choice.options, id: \.value) { option in PanelOptionLabel(option: option).tag(option.value) }
        }
    }
}

/// The navigation bar's search field for a compact toolbar's search (#1422, iPhone); iOS only.
struct PanelNavigationSearch: ViewModifier {
    let search: PanelSearch?
    let model: PanelTabModel

    func body(content: Content) -> some View {
        #if os(iOS)
        if let search {
            content.searchable(
                text: Binding(
                    get: { model.value(of: search.id)?.stringValue ?? "" },
                    set: { model.setValue(.string($0), for: search.id, debounced: true) }),
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text(search.placeholder ?? String(localized: "Search", bundle: #bundle)))
        } else {
            content
        }
        #else
        content
        #endif
    }
}
