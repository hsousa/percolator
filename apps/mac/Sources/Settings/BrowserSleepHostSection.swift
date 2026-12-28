import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Settings > Agents: `browser.sleepTabs` (#1666, default on): the host's hidden browser tabs sleep. Absent for a daemon
/// without it.
struct BrowserSleepHostSection: View {
    let host: HostScope
    let editor: HostSettingEditor
    let readOnly: Bool

    var body: some View {
        if let isOn = BrowserSleepSetting.isOn(host.store.hostSettings) {
            Section {
                Toggle(isOn: Binding(
                    get: { isOn },
                    set: { on in Task { await editor.set(HostSettingKey.browserSleepTabs, .bool(on), readOnly: readOnly) } }
                )) {
                    Text(verbatim: BrowserSleepSetting.title)
                }
                .disabled(readOnly)
                .toggleStyle(.switch)
                .accessibilityIdentifier("agents-browser-sleep")
                .settingDetail { Text(verbatim: BrowserSleepSetting.detail) }
            } header: {
                Text(verbatim: BrowserSleepSetting.section)
            }
        }
    }
}
