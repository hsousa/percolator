import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A connected host's `browser.issueSection` (#1707) on its settings page: an issue's page shows its session. Shown while the
/// host publishes it.
struct BrowserIssueSectionSection: View {
    let host: HostConnection
    @State private var errorMessage: String?

    var body: some View {
        if let isOn = BrowserIssueSectionSetting.isOn(host.store.hostSettings) {
            Section {
                Toggle(isOn: Binding(get: { isOn }, set: write)) { Text(verbatim: BrowserIssueSectionSetting.title) }
                    .accessibilityIdentifier("host-settings-browser-issue-section")
                if let errorMessage {
                    Text(verbatim: errorMessage)
                        .font(.footnote)
                        .foregroundStyle(Color.statusError)
                        .accessibilityIdentifier("host-settings-browser-issue-section-error")
                }
            } footer: {
                Text(verbatim: BrowserIssueSectionSetting.detail)
            }
        }
    }

    private func write(_ on: Bool) {
        let store = host.store
        Task {
            do {
                try await store.setHostSetting(HostSettingKey.browserIssueSection, .bool(on))
                errorMessage = nil
            } catch {
                errorMessage = ErrorMessage.text(for: error)
            }
        }
    }
}
