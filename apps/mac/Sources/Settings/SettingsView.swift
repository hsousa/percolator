import SwiftUI

/// The app's Settings window (⌘,). The tab follows `AppModel.settingsTab`, so the host popover's "Manage Hosts…" and a
/// state view's "Edit…" (`AppModel.hostToEdit`) open it on Hosts.
struct SettingsView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        TabView(selection: $app.settingsTab) {
            Tab("General", systemImage: "gearshape", value: SettingsTab.general) {
                GeneralPane()
            }
            Tab("Accounts", systemImage: "person.2", value: SettingsTab.accounts) {
                AccountsPane()
            }
            Tab("Hosts", systemImage: "desktopcomputer", value: SettingsTab.hosts) {
                HostsPane()
            }
            Tab("Devices", systemImage: "iphone.and.arrow.forward", value: SettingsTab.devices) {
                DevicesPane()
            }
        }
        .frame(width: 560, height: 620)
    }
}
