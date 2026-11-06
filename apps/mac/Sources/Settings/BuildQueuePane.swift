import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Settings > Build queue for the picked host: whether the daemon's `xcodebuild`/`swift` queue shims are on, whether the
/// user-level shims are installed, and each pool's budget. Writes go through `host.setSetting` (`setHostSetting`); the
/// new value arrives by the `host.settings` event / slots snapshot, so the controls always show what the host holds.
struct BuildQueuePane: View {
    let host: HostScope
    @Environment(\.hostPaneReadOnly) private var readOnly
    @State private var editor: HostSettingEditor

    init(host: HostScope) {
        self.host = host
        let store = host.store
        _editor = State(initialValue: HostSettingEditor { key, value in try await store.setHostSetting(key, value) })
    }

    var body: some View {
        let model = BuildQueuePaneModel(settings: host.store.hostSettings, pools: host.slots.snapshot.pools)
        HostSettingsPaneShell(
            paneID: "build-queue-pane", loadingID: "build-queue-loading", isLoading: model.isLoading, editor: editor
        ) {
            form(model, editable: !readOnly)
        }
    }

    private func form(_ model: BuildQueuePaneModel, editable: Bool) -> some View {
        Form {
            Section {
                Toggle("Queue builds and tests", isOn: Binding(
                    get: { model.shimsOn },
                    set: { set(BuildQueuePaneModel.shimsKey, .bool($0), readOnly: !editable) }
                ))
                .disabled(!editable)
                .accessibilityIdentifier("build-queue-shims")
                LabeledContent("User shims") {
                    Text(verbatim: model.userShimsText).foregroundStyle(.secondary)
                        .accessibilityIdentifier("build-queue-user-shims")
                }
            } header: {
                Text("Shims")
            } footer: {
                Text("Agents and terminals run xcodebuild and swift through the host's build queue.")
            }
            if !model.rows.isEmpty {
                Section("Budgets") {
                    ForEach(model.rows) { row in
                        Picker(selection: Binding(
                            get: { row.budget },
                            set: { set(BuildQueuePaneModel.budgetKey(row.name), .int($0), readOnly: !editable) }
                        )) {
                            ForEach(row.options, id: \.self) { Text($0, format: .number).tag($0) }
                        } label: {
                            Text(verbatim: row.name)
                            Text("\(row.used) in use")
                        }
                        .disabled(!editable)
                        .accessibilityIdentifier(row.accessibilityID)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func set(_ key: String, _ value: HostSettingValue, readOnly: Bool) {
        let editor = editor
        Task { await editor.set(key, value, readOnly: readOnly) }
    }
}
