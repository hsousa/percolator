import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A connected host's `browser.sleepTabs` (#1666) on its settings page: its hidden browser tabs sleep. Shown while the
/// host publishes it.
struct BrowserSleepSection: View {
    let host: HostConnection
    @State private var errorMessage: String?

    var body: some View {
        if let isOn = BrowserSleepSetting.isOn(host.store.hostSettings) {
            Section {
                Toggle(isOn: Binding(get: { isOn }, set: { write($0) })) { Text(verbatim: BrowserSleepSetting.title) }
                    .accessibilityIdentifier("host-settings-browser-sleep")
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

    private func write(_ on: Bool) {
        let store = host.store
        Task {
            do {
                try await store.setHostSetting(HostSettingKey.browserSleepTabs, .bool(on))
                errorMessage = nil
            } catch {
                errorMessage = ErrorMessage.text(for: error)
            }
        }
    }
}
