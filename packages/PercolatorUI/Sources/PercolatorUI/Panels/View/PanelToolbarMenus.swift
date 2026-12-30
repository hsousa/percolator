import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The toolbar controls' values as bindings, wherever they draw (the bar, a menu, the navigation bar).
extension PanelTabModel {
    func binding(_ choice: PanelChoice) -> Binding<String> {
        Binding(get: { self.shownValue(of: choice) }, set: { self.setValue(.string($0), for: choice.id, debounced: false) })
    }

    func binding(_ toggle: PanelToggle) -> Binding<Bool> {
        Binding(
            get: { self.value(of: toggle.id)?.boolValue ?? toggle.value },
            set: { self.setValue(.bool($0), for: toggle.id, debounced: false) })
    }
}

struct PanelOptionLabel: View {
    let option: PanelOption
    var title: String?

    var body: some View {
        if let symbol = option.symbol { Label(title ?? option.title, systemImage: symbol) } else { Text(title ?? option.title) }
    }
}

/// A picker whose options have headings (#1656), as a menu's content: each under its heading by its short title. Toggles,
/// not a `Picker`: one picker can't span several sections of a menu.
struct PanelOptionList: View {
    let choice: PanelChoice
    let model: PanelTabModel

    static func needed(for choice: PanelChoice) -> Bool { choice.options.contains { $0.section != nil || $0.shortTitle != nil } }

    var body: some View {
        let shown = model.shownValue(of: choice)
        ForEach(PanelToolbarFold.optionSections(choice.options)) { section in
            Section {
                ForEach(section.options, id: \.value) { option in
                    Toggle(isOn: Binding(get: { option.value == shown }, set: { _ in model.pick(option.value, for: choice) })) {
                        PanelOptionLabel(option: option, title: option.shortTitle)
                    }
                }
            } header: {
                if let title = section.title { Text(title) }
            }
        }
    }
}

/// The bar's menu for a picker with headings or a prominent one: closed it shows the option's whole title, cut when `isTight`.
struct PanelPickerMenu: View {
    let choice: PanelChoice
    let model: PanelTabModel
    var isTight = false
    @Environment(\.panelGeometry) private var geometry

    var body: some View {
        let shown = model.shownValue(of: choice)
        let title = choice.options.first { $0.value == shown }?.title ?? choice.title ?? ""
        let menu = Menu {
            PanelOptionList(choice: choice, model: model)
        } label: {
            label(title)
        }
        .help(choice.title ?? title)
        .accessibilityLabel(choice.title ?? title)
        .accessibilityValue(title)
        .accessibilityIdentifier(PanelIDs.toolbar(choice.id))
        if isTight {
            // Its ideal width is what `ViewThatFits` asks for: it fits cut, then takes the room there is.
            menu.frame(minWidth: geometry.pickerMinWidth, idealWidth: geometry.pickerMinWidth, maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
        } else {
            menu.fixedSize()
        }
    }

    private func label(_ title: String) -> some View {
        #if os(iOS)
        HStack(spacing: Spacing.xs) {
            Text(title).lineLimit(1)
            Image(systemName: "chevron.up.chevron.down").imageScale(.small).accessibilityHidden(true)
        }
        .frame(minHeight: geometry.minHitTarget)
        .contentShape(.rect)
        #else
        Text(title).lineLimit(1)
        #endif
    }
}

/// What a toolbar menu lists: its controls, then Clear Filters when any of them states a default.
struct PanelToolbarMenuContent: View {
    let menu: PanelToolbarMenu
    let selectedRows: [String]?
    let runner: PanelActionRunner

    var body: some View {
        ForEach(PanelToolbarFold.menuSections(menu), id: \.first) { indices in
            Section {
                ForEach(indices, id: \.self) { index in
                    PanelToolbarMenuEntry(item: menu.items[index], index: index, menu: menu.id, selectedRows: selectedRows, runner: runner)
                }
            }
        }
        if menu.items.contains(where: PanelToolbarFold.isFilter) {
            Section {
                Button(String(localized: "Clear Filters", bundle: #bundle)) { runner.model.clearFilters(in: menu) }
                    .disabled(runner.model.activeFilters(in: menu) == 0)
            }
        }
    }
}

/// A toolbar menu's button in the bar: its symbol (its title without one), filled and with their count while filters are active.
struct PanelToolbarMenuButton: View {
    let menu: PanelToolbarMenu
    let selectedRows: [String]?
    let runner: PanelActionRunner

    var body: some View {
        let active = runner.model.activeFilters(in: menu)
        Menu {
            PanelToolbarMenuContent(menu: menu, selectedRows: selectedRows, runner: runner)
        } label: {
            if let symbol = menu.symbol {
                if active > 0 {
                    Label("\(active)", systemImage: symbol).labelStyle(.titleAndIcon).symbolVariant(.fill)
                } else {
                    Image(systemName: symbol)
                }
            } else {
                Text(PanelText.menuTitle(menu.title, active: active))
            }
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help(menu.title)
        .accessibilityLabel(menu.title)
        .accessibilityValue(PanelText.activeFilters(active))
        .accessibilityIdentifier(PanelIDs.toolbar(menu.id))
    }
}

/// The same button in the iPhone's navigation bar, beside ⋯.
struct PanelPaneBarMenuButton: View {
    let menu: PanelToolbarMenu
    let selectedRows: [String]?
    let runner: PanelActionRunner

    var body: some View {
        let active = runner.model.activeFilters(in: menu)
        Menu {
            PanelToolbarMenuContent(menu: menu, selectedRows: selectedRows, runner: runner)
        } label: {
            HStack(spacing: 0) {
                PaneBarIcon(systemImage: menu.symbol ?? "ellipsis").symbolVariant(active > 0 ? .fill : .none)
                if active > 0 { Text("\(active)").font(.footnote.weight(.semibold)).monospacedDigit().padding(.trailing, Spacing.s) }
            }
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .help(menu.title)
        .accessibilityLabel(menu.title)
        .accessibilityValue(PanelText.activeFilters(active))
        .accessibilityIdentifier(PanelIDs.toolbar(menu.id))
    }
}
