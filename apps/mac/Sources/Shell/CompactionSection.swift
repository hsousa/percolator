import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// When a project's agents compact their conversation (#911), git projects only: `agent.autoCompactAfter` (a finished
/// turn at or over this much context queues a compaction; Off = never) and `agent.idleCompaction` (compact an idle
/// conversation before its prompt cache expires), each with its scope column. Rules: Client `AutoCompactSetting`.
struct CompactionSection: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope

    var body: some View {
        let setting = AutoCompactSetting(project: project)
        Section {
            ScopedSettingRow(title: "Compact After", key: .autoCompactAfter, project: project, scene: scene, host: host) {
                Picker("Compact After", selection: Binding(get: { setting.tokens }, set: { send(setting.write(tokens: $0)) })) {
                    ForEach(setting.options, id: \.tokens) { option in Text(verbatim: option.title).tag(option.tokens) }
                }
                .accessibilityIdentifier("settings-compact-after")
            }
            ScopedSettingRow(title: "Compact When Idle", key: .idleCompaction, project: project, scene: scene, host: host) {
                Toggle("Compact When Idle", isOn: Binding(get: { setting.idleCompaction }, set: { send(setting.write(idleCompaction: $0)) }))
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("settings-compact-idle")
            }
        } header: {
            Text("Context")
        } footer: {
            Text("Agents compact their conversation when a turn ends with this much context; Off never does. An idle conversation is compacted just before its prompt cache expires.")
        }
    }

    private func send(_ write: SettingWrite?) {
        sendSetting(write, project: project.id, scene: scene, store: host.store)
    }
}
