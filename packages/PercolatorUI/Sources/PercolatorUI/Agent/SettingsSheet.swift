#if os(iOS)
import SwiftUI

/// Presents the settings sheet (#1077) from the toolbar row itself, so a ladder step never dismisses it, and shows a
/// refused pick once the sheet is gone.
struct SettingsSheetPresentation: ViewModifier {
    let state: StatusBarState
    let refusal: PickRefusal?
    let model: @MainActor () -> SettingsSheetModel
    let perform: @MainActor (SettingsMenuNode.Action) -> Void

    func body(content: Content) -> some View {
        @Bindable var state = state
        return content
            .sheet(
                isPresented: $state.showsSettingsSheet, onDismiss: { [state] in state.settingsSheetDismissed() },
                content: {
                    SettingsSheet(model: model(), state: state, perform: perform)
                        .onAppear { [state] in state.settingsSheetAppeared() }
                })
            .onChange(of: refusal?.message, initial: true) { _, message in
                if message != nil { state.refusalArrived() }
            }
            .alert(
                Text("Couldn’t update the agent", bundle: .module),
                isPresented: Binding(
                    get: { state.showsRefusal(refusal != nil) },
                    set: { if !$0 { refusal?.dismiss() } })
            ) {
                Button(role: .cancel) {} label: { Text("OK", bundle: .module) }
            } message: {
                Text(verbatim: refusal?.message ?? "")
            }
    }
}

/// The sheet's latest model, for its pushed pages.
@MainActor @Observable final class ShownSettingsSheet {
    var model: SettingsSheetModel?
}

/// A pushed page, redrawn when the agent changes under it.
struct SettingsSheetPage<Content: View>: View {
    let shown: ShownSettingsSheet
    let id: String
    let content: (SettingsSheetModel?, String) -> Content

    var body: some View { content(shown.model, id) }
}

/// Settings-style rows, each pushing its checked list; a pick applies at once (spinner on its row) and pops to the root.
struct SettingsSheet: View {
    let model: SettingsSheetModel
    let state: StatusBarState
    let perform: @MainActor (SettingsMenuNode.Action) -> Void
    @State private var path: [String] = []
    /// What pushed pages read: a destination closure keeps the values it captured, observable state redraws it.
    @State private var shown = ShownSettingsSheet()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    ForEach(model.rows, id: \.id) { row in rootRow(row) }
                } footer: {
                    if let footer = model.footer { Text(verbatim: footer) }
                }
            }
            .navigationTitle(Text("Agent settings", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                        .accessibilityIdentifier("composer-settings-close")
                }
            }
            .navigationDestination(for: String.self) { id in
                SettingsSheetPage(shown: shown, id: id, content: page)
            }
        }
        .presentationDetents([.medium, .large])
        .onChange(of: model.rows, initial: true) { shown.model = model }
        // A list that went away (a provider switch, a new catalog) takes its page with it.
        .onChange(of: model.reachable(path)) { _, kept in
            if kept != path { path = kept }
        }
    }

    private func rootRow(_ row: SettingsMenuNode) -> some View {
        let id = row.id ?? ""
        let field = SettingsSheetModel.field(of: row)
        return NavigationLink(value: id) {
            if field == nil {
                label(row)
            } else {
                LabeledContent {
                    if state.pending == field {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(verbatim: row.badge ?? "")
                    }
                } label: {
                    Text(verbatim: row.title)
                }
            }
        }
        .disabled(state.pending != nil)
        .accessibilityIdentifier(id)
    }

    private func page(_ model: SettingsSheetModel?, _ id: String) -> some View {
        let page = model?.page(id)
        return List {
            ForEach(Array(SettingsSheetModel.sections(page?.children ?? []).enumerated()), id: \.offset) { _, section in
                Section {
                    ForEach(Array(section.rows.enumerated()), id: \.offset) { _, row in pageRow(row) }
                } header: {
                    if let title = section.title { Text(verbatim: title) }
                } footer: {
                    if let help = section.help { Text(verbatim: help) }
                }
            }
        }
        .navigationTitle(Text(verbatim: page?.title ?? ""))
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func pageRow(_ row: SettingsMenuNode) -> some View {
        switch row.kind {
        case .submenu:
            NavigationLink(value: row.id ?? "") { label(row) }.accessibilityIdentifier(row.id ?? "")
        case .item:
            Button { pick(row) } label: {
                HStack {
                    label(row)
                    Spacer()
                    if row.isChecked {
                        Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityHidden(true)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!row.isEnabled || state.pending != nil)
            .accessibilityAddTraits(row.isChecked ? .isSelected : [])
            .accessibilityIdentifier(row.id ?? "")
        case .note, .header, .separator:
            label(row).foregroundStyle(.secondary).accessibilityIdentifier(row.id ?? "")
        }
    }

    /// Title over its detail (a model's description, a mode's, a disabled row's reason), after the symbol or mark.
    private func label(_ row: SettingsMenuNode) -> some View {
        HStack(spacing: Spacing.m) {
            if let symbol = row.symbol {
                Image(systemName: symbol).frame(minWidth: 20).accessibilityHidden(true)
            } else if let icon = row.icon {
                ProviderMark(icon: icon).frame(minWidth: 20)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: row.title)
                if let detail = (row.isEnabled ? nil : row.help) ?? row.subtitle ?? row.badge {
                    Text(verbatim: detail).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func pick(_ row: SettingsMenuNode) {
        guard let action = row.action else { return }
        if case .setUp = action {
            // Opens the host's settings, once the sheet is out of the way.
            state.closeSettingsSheet { perform(action) }
        } else {
            path = []
            perform(action)
        }
    }
}
#endif
