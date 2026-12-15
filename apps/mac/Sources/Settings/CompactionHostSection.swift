import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The host's compaction defaults (#911, Settings > Agents): `agent.autoCompactAfter` and `agent.idleCompaction` in the
/// global config; a project overrides them in its own settings. Rules: Client `AutoCompactSetting`.
struct CompactionHostSection: View {
    let host: HostScope
    let editor: HostSettingEditor
    let readOnly: Bool

    var body: some View {
        let setting = AutoCompactSetting(host: host.store.hostSettings)
        Section {
            Picker("Compact After", selection: Binding(
                get: { setting.tokens },
                set: { tokens in Task { await editor.set(HostSettingKey.autoCompactAfter, .int(tokens), readOnly: readOnly) } }
            )) {
                ForEach(setting.options, id: \.tokens) { option in Text(verbatim: option.title).tag(option.tokens) }
            }
            .disabled(readOnly)
            .accessibilityIdentifier("agents-compact-after")
            Toggle("Compact When Idle", isOn: Binding(
                get: { setting.idleCompaction },
                set: { on in Task { await editor.set(HostSettingKey.idleCompaction, .bool(on), readOnly: readOnly) } }
            ))
            .disabled(readOnly)
            .toggleStyle(.switch)
            .accessibilityIdentifier("agents-compact-idle")
        } header: {
            Text("Context")
        } footer: {
            Text("""
                Agents compact their conversation when a turn ends with this much context; Off never does. An idle conversation \
                is compacted just before its prompt cache expires. Projects can override both.
                """)
        }
        Section {
            Toggle("Continue After Limit Resets", isOn: Binding(
                get: { LimitResumeSetting(host: host.store.hostSettings).isOn },
                set: { on in Task { await editor.set(HostSettingKey.autoResumeOnLimit, .bool(on), readOnly: readOnly) } }
            ))
            .disabled(readOnly)
            .toggleStyle(.switch)
            .accessibilityIdentifier("agents-limit-resume")
        } header: {
            Text("Usage Limits")
        } footer: {
            Text("""
                When an agent stops at a usage limit with a known reset time, it is told to continue a minute after the \
                reset. Projects can override this.
                """)
        }
    }
}
