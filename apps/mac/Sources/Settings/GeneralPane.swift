import PercolatorClient
import SwiftUI

/// Settings > General: preferences of this Mac client (kept in its `UserDefaults`, never sent to a daemon).
struct GeneralPane: View {
    @AppStorage(ProviderBadgeMode.storageKey) private var providerBadgeMode = ProviderBadgeMode.default.rawValue
    @AppStorage(LinkOpenMode.storageKey) private var linkOpenMode = LinkOpenMode.default.rawValue

    /// The stored string read as a mode, so an unreadable one shows the default.
    private var mode: Binding<String> {
        Binding(get: { ProviderBadgeMode(stored: providerBadgeMode).rawValue }, set: { providerBadgeMode = $0 })
    }

    /// The stored string read as a link mode (#256), so an unreadable one shows the default.
    private var linkMode: Binding<String> {
        Binding(get: { LinkOpenMode(stored: linkOpenMode).rawValue }, set: { linkOpenMode = $0 })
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
            Section {
                Picker("Open links in", selection: linkMode) {
                    Text("Session browser").tag(LinkOpenMode.sessionBrowser.rawValue)
                    Text("System browser").tag(LinkOpenMode.systemBrowser.rawValue)
                }
                .accessibilityIdentifier("settings-link-open-mode")
            } footer: {
                Text("""
                    A click on a link in a transcript, or a ⌘-click on one in a terminal, opens it in the chosen browser; \
                    ⌘-click in a transcript opens it in the other one. This setting stays on this Mac.
                    """)
            }
            PortForwardSettingsSection()
        }
        .formStyle(.grouped)
    }
}
