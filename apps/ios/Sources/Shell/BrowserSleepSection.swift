import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A connected host's `browser.sleepTabs` (#1666) on its settings page: its hidden browser tabs sleep, and below it
/// `browser.memoryLimitGB` (#1675). Shown while the host publishes them.
struct BrowserSleepSection: View {
    let host: HostConnection
    @State private var errorMessage: String?

    var body: some View {
        if let isOn = BrowserSleepSetting.isOn(host.store.hostSettings) {
            Section {
                Toggle(isOn: Binding(get: { isOn }, set: { write(HostSettingKey.browserSleepTabs, .bool($0)) })) { Text(verbatim: BrowserSleepSetting.title) }
                    .accessibilityIdentifier("host-settings-browser-sleep")
                if let limit = BrowserMemoryLimitPicker(host.store.hostSettings) {
                    Picker(selection: Binding(
                        get: { limit.selection },
                        set: { write(HostSettingKey.browserMemoryLimitGB, BrowserMemoryLimitPicker.value($0)) }
                    )) {
                        ForEach(limit.choices, id: \.self) { Text(verbatim: limit.label($0)).tag($0) }
                    } label: {
                        Text(verbatim: BrowserMemoryLimitPicker.title)
                    }
                    .accessibilityIdentifier("host-settings-browser-memory-limit")
                }
                if let errorMessage {
                    Text(verbatim: errorMessage)
                        .font(.footnote)
                        .foregroundStyle(Color.statusError)
                        .accessibilityIdentifier("host-settings-browser-sleep-error")
                }
            } footer: {
                Text(verbatim: BrowserSleepSetting.detail)
            }
        }
    }

    private func write(_ key: String, _ value: HostSettingValue) {
        let store = host.store
        Task {
            do {
                try await store.setHostSetting(key, value)
                errorMessage = nil
            } catch {
                errorMessage = ErrorMessage.text(for: error)
            }
        }
    }
}
