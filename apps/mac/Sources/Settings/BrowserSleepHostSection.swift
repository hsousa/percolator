import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Settings > Agents: `browser.sleepTabs` (#1666, default on): the host's hidden browser tabs sleep, and below it
/// `browser.memoryLimitGB` (#1675), then `browser.issueSection` (#1707). Absent for a daemon without them.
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
                if let limit = BrowserMemoryLimitPicker(host.store.hostSettings) {
                    Picker(selection: Binding(
                        get: { limit.selection },
                        set: { choice in
                            Task { await editor.set(HostSettingKey.browserMemoryLimitGB, BrowserMemoryLimitPicker.value(choice), readOnly: readOnly) }
                        }
                    )) {
                        ForEach(limit.choices, id: \.self) { Text(verbatim: limit.label($0)).tag($0) }
                    } label: {
                        Text(verbatim: BrowserMemoryLimitPicker.title)
                    }
                    .disabled(readOnly)
                    .accessibilityIdentifier("agents-browser-memory-limit")
                    .settingDetail { Text(verbatim: BrowserMemoryLimitPicker.detail) }
                }
                if let showsSessions = BrowserIssueSectionSetting.isOn(host.store.hostSettings) {
                    Toggle(isOn: Binding(
                        get: { showsSessions },
                        set: { on in Task { await editor.set(HostSettingKey.browserIssueSection, .bool(on), readOnly: readOnly) } }
                    )) {
                        Text(verbatim: BrowserIssueSectionSetting.title)
                    }
                    .disabled(readOnly)
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("agents-browser-issue-section")
                    .settingDetail { Text(verbatim: BrowserIssueSectionSetting.detail) }
                }
            } header: {
                Text(verbatim: BrowserSleepSetting.section)
            }
        }
    }
}
