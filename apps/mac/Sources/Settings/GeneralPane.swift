import PercolatorClient
import SwiftUI

/// Settings > General: preferences of this Mac client (kept in its `UserDefaults`, never sent to a daemon).
struct GeneralPane: View {
    @AppStorage(ProviderBadgeMode.storageKey) private var providerBadgeMode = ProviderBadgeMode.default.rawValue

    /// The stored string read as a mode, so an unreadable one shows the default.
    private var mode: Binding<String> {
        Binding(get: { ProviderBadgeMode(stored: providerBadgeMode).rawValue }, set: { providerBadgeMode = $0 })
    }

    var body: some View {
        Form {
            Section {
                Picker("Provider badge", selection: mode) {
                    Text("Always").tag(ProviderBadgeMode.always.rawValue)
                    Text("When different from the project default").tag(ProviderBadgeMode.different.rawValue)
                    Text("Never").tag(ProviderBadgeMode.never.rawValue)
                }
                .accessibilityIdentifier("settings-provider-badge")
            } footer: {
                Text("Whether a session's row in the sidebar names the provider that runs its agent.")
            }
        }
        .formStyle(.grouped)
    }
}
