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
            let ids = items.compactMap(Self.valueID)
            let key = PanelPaneBarKey(
                items: items, compact: layout,
                // A program may repeat an id: the first wins, never a trap.
                values: Dictionary(ids.compactMap { id in model.value(of: id).map { (id, $0) } }, uniquingKeysWith: { first, _ in first }),
                busy: items.indices.compactMap { index in
                    guard case .button(let action) = items[index] else { return nil }
                    let id = PanelIDs.toolbarItem(action, at: index)
                    return model.isBusy(id) ? id : nil
                },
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
        case .search, .button, .spacer, .unknown: nil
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
    let selectedRows: [String]?
    let runner: PanelActionRunner

    var body: some View {
        switch item {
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
            Toggle(toggle.title, isOn: boolBinding(toggle.id))
        case .button(let action):
            let id = PanelIDs.toolbarItem(action, at: index)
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
        Picker(choice.title ?? "", selection: stringBinding(choice.id)) {
            ForEach(choice.options, id: \.value) { option in
                if let symbol = option.symbol { Label(option.title, systemImage: symbol).tag(option.value) } else { Text(option.title).tag(option.value) }
            }
        }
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

/// A row's detail in place of the list (#1422, `PanelDetailPlacement.pushed`): a back bar naming the row, then the
/// detail. Back clears the selection.
struct PanelPushedDetail<Detail: View>: View {
    let row: PanelRow
    let back: () -> Void
    @ViewBuilder let detail: Detail
    @Environment(\.panelGeometry) private var geometry

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Spacing.s) {
                Button(action: back) {
                    Label(String(localized: "Back", bundle: #bundle), systemImage: "chevron.backward")
                        .frame(minHeight: geometry.minHitTarget)
                        .contentShape(.rect)
                }
                .accessibilityIdentifier("panel-detail-back")
                Text(row.title).font(.headline).lineLimit(1).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, geometry.toolbarPadding)
            Divider()
            detail.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
