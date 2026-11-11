import SwiftUI

/// The app's Settings window (⌘,): a sidebar with the App group (General, Hosts) and the Host group, led by the
/// host picker (its first row: a Menu in a section header gets a doubled accessibility identifier), whose panes show
/// the picked host (`AppModel.settingsHost`). The selection follows
/// `AppModel.settingsTab`, so the host popover's "Manage Hosts…" and a state view's "Edit…" (`AppModel.hostToEdit`)
/// open it on Hosts.
struct SettingsView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        NavigationSplitView {
            List(selection: $app.settingsTab) {
                Section("App") {
                    row("General", "gearshape", .general, id: "general")
                    row("Hosts", "desktopcomputer", .hosts, id: "hosts")
                }
                Section("Host") {
                    HostPicker()
                    row("Agents", "cpu", .agents, id: "agents")
                    row("Accounts", "person.2", .accounts, id: "accounts")
                    row("Devices", "iphone.and.arrow.forward", .devices, id: "devices")
                    row("Remote access", "antenna.radiowaves.left.and.right", .remoteAccess, id: "remote-access")
                    row("Build queue", "hammer", .buildQueue, id: "build-queue")
                    row("Session naming", "textformat", .sessionNaming, id: "session-naming")
                    row("Browser sites", "globe", .browserSites, id: "browser-sites")
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 190, max: 240)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            detail
        }
        // Fits a 1024x768 screen with the Dock (the UI-test VM): window chrome adds ~90 pt to the content height.
        // The window's own size and resizability: `SettingsWindowSizing` (the scene ignores this frame's ideal/max).
        .frame(
            minWidth: SettingsWindowSizing.minSize.width, maxWidth: .infinity,
            minHeight: SettingsWindowSizing.minSize.height, maxHeight: .infinity
        )
        .background(SettingsWindowSizing().frame(width: 0, height: 0).accessibilityHidden(true))
    }

    private func row(_ title: LocalizedStringKey, _ symbol: String, _ tab: SettingsTab, id: String) -> some View {
        Label(title, systemImage: symbol)
            .tag(tab)
            .accessibilityIdentifier("settings-pane-\(id)")
    }

    @ViewBuilder private var detail: some View {
        switch app.settingsTab {
        case .general: GeneralPane()
        case .hosts: HostsPane()
        case .agents: HostPaneContainer { AgentsPane(host: $0).id($0.ref) }
        case .accounts: HostPaneContainer { AccountsPane(host: $0).id($0.ref) }
        case .devices: HostPaneContainer { DevicesPane(host: $0).id($0.ref) }
        case .remoteAccess: HostPaneContainer { RemoteAccessPane(host: $0).id($0.ref) }
        case .buildQueue: HostPaneContainer { BuildQueuePane(host: $0).id($0.ref) }
        case .sessionNaming: HostPaneContainer { SessionNamingPane(host: $0).id($0.ref) }
        case .browserSites: HostPaneContainer { BrowserSitesPane(host: $0).id($0.ref) }
        }
    }
}
