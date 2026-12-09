import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The simulator service rows (#1323) for the host's defaults (`SimulatorServicesPage`) and a project's overrides: one
/// section per group, its toggle first and its parts under it while any of it runs, each with its effect, memory, where its
/// value comes from and Reset. Ids: `sim-service-<id>` (toggle), `-origin`, `-reset`. Rows come from
/// `SimulatorServicesPresentation`; the enclosing `Form` animates parts in and out (`animatesSimulatorServiceParts`).
struct SimulatorServiceSections: View {
    let groups: [SimulatorServicesPresentation.Group]
    let editable: Bool
    let resetTitle: String
    let set: (String, Bool) -> Void
    let reset: (String) -> Void

    var body: some View {
        ForEach(groups) { group in
            Section {
                row(group.row)
                if group.showsParts {
                    ForEach(group.subgroups) { part in
                        row(part).padding(.leading, Spacing.l)
                    }
                }
            }
        }
    }

    private func row(_ row: SimulatorServicesPresentation.Row) -> some View {
        Toggle(isOn: Binding(get: { row.running }, set: { set(row.id, $0) })) {
            Text(verbatim: row.name)
        }
        .disabled(!editable)
        .accessibilityIdentifier(row.accessibilityID)
        .settingDetail {
            Text(verbatim: row.effect)
            // Keyed by its text: a grouped Form's accessibility copy would otherwise keep the first value.
            if !row.facts.isEmpty {
                Text(verbatim: row.facts)
                    .accessibilityIdentifier("\(row.accessibilityID)-origin")
                    .id(row.facts)
            }
            ForEach(row.suggestions, id: \.self) { suggestion in
                Label(String(localized: "Suggested by \(suggestion)"), systemImage: "lightbulb")
            }
            if let drift = row.drift { Label(drift, systemImage: "exclamationmark.triangle") }
            if row.canReset {
                Button(resetTitle) { reset(row.id) }
                    .buttonStyle(.link)
                    .foregroundStyle(Color.accentColor)
                    .disabled(!editable)
                    .accessibilityIdentifier("\(row.accessibilityID)-reset")
            }
        }
    }
}

/// The host's service defaults, pushed from Settings > Simulators (`simulator-services-page`). The new values arrive by the
/// `host.settings` event, so the rows show what the host holds.
struct SimulatorServicesPage: View {
    let host: HostScope
    @Environment(\.hostPaneReadOnly) private var readOnly
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var editor: HostSettingEditor

    init(host: HostScope) {
        self.host = host
        let store = host.store
        _editor = State(initialValue: HostSettingEditor { key, value in try await store.setHostSetting(key, value) })
    }

    var body: some View {
        let groups = SimulatorServicesPresentation.hostGroups(host.store.hostSettings?.simulatorServices)
        HostSettingsPaneShell(
            paneID: "simulator-services-page", loadingID: "simulator-services-loading", isLoading: groups == nil, editor: editor
        ) {
            Form {
                Section {
                    Text(verbatim: SimulatorServicesPresentation.hostFooter).foregroundStyle(.secondary)
                }
                SimulatorServiceSections(
                    groups: groups ?? [], editable: !readOnly, resetTitle: SimulatorServicesPresentation.resetToBuiltIn,
                    set: { id, running in
                        write(SimulatorServicesPresentation.hostWrites(id, running: running, in: groups ?? []))
                    },
                    reset: { id in write(SimulatorServicesPresentation.hostReset(id, in: groups ?? [])) })
            }
            .formStyle(.grouped)
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: groups?.map(\.showsParts))
        }
        .navigationTitle(SimulatorServicesPresentation.hostTitle)
        .navigationBarBackButtonHidden() // the window toolbar has Back and Forward (`SettingsView`)
    }

    private func write(_ changes: [(key: String, value: HostSettingValue)]) {
        let editor = editor, readOnly = readOnly
        Task {
            for change in changes {
                await editor.set(change.key, change.value, readOnly: readOnly)
            }
        }
    }
}
