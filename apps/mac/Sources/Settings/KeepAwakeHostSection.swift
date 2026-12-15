import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Settings > Agents: `host.keepAwake` (#714, global config, default on): the host doesn't idle-sleep while an agent
/// works. The daemon holds the assertion; this only writes the setting. Absent for a daemon without it.
struct KeepAwakeHostSection: View {
    let host: HostScope
    let editor: HostSettingEditor
    let readOnly: Bool

    var body: some View {
        let settings = host.store.hostSettings
        if KeepAwakePresentation.isOffered(settings) {
            Section {
                Toggle(KeepAwakePresentation.title(), isOn: Binding(
                    get: { KeepAwakePresentation.isOn(settings) },
                    set: { on in Task { await editor.set(HostSettingKey.keepAwake, .bool(on), readOnly: readOnly) } }
                ))
                .disabled(readOnly)
                .toggleStyle(.switch)
                .accessibilityIdentifier("agents-keep-awake")
            } header: {
                Text("Sleep")
            } footer: {
                Text(verbatim: KeepAwakePresentation.detail())
            }
        }
    }
}
