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
                    row("Accounts", "person.2", .accounts, id: "accounts")
                    row("Devices", "iphone.and.arrow.forward", .devices, id: "devices")
                    row("Remote access", "antenna.radiowaves.left.and.right", .remoteAccess, id: "remote-access")
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 190, max: 240)
        } detail: {
            detail
        }
        // Fits a 1024x768 screen with the Dock (the UI-test VM): window chrome adds ~90 pt to the content height.
        .frame(minWidth: 560, idealWidth: 760, minHeight: 460, idealHeight: 560)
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
        case .accounts: HostPaneContainer { AccountsPane(host: $0).id($0.ref) }
        case .devices: HostPaneContainer { DevicesPane(host: $0).id($0.ref) }
        case .remoteAccess: HostPaneContainer { RemoteAccessPane(host: $0).id($0.ref) }
        }
    }
}
