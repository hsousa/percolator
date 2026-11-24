import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The host's spawn budget (#940, ADR 0023, Settings > Agents): `sessions.spawnBudget` in the global config, how many
/// sessions an agent may start after one Allow before it asks again. Rules: Client `SpawnBudgetSetting`.
struct SpawnBudgetHostSection: View {
    let host: HostScope
    let editor: HostSettingEditor
    let readOnly: Bool

    var body: some View {
        let setting = SpawnBudgetSetting(host: host.store.hostSettings)
        Section {
            Stepper(value: Binding(
                get: { setting.total },
                set: { value in
                    guard let next = setting.write(value) else { return }
                    Task { await editor.set(HostSettingKey.spawnBudget, .int(next), readOnly: readOnly) }
                }
            ), in: SpawnBudgetSetting.range) {
                Text("Sessions an agent may start without asking: \(setting.total)")
            }
            .disabled(readOnly)
            .accessibilityIdentifier("agents-spawn-budget")
        } header: {
            Text("Sessions")
        } footer: {
            Text("""
                After you allow an agent to start a session, it may start this many in all, all at once, before it asks again. \
                You can revoke it per session.
                """)
        }
        .id(editor.refreshToken)
    }
}
