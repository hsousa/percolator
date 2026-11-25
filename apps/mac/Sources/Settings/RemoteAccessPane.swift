import PercolatorClient
import PercolatorUI
import SwiftUI

/// Settings > Remote for the picked host (#964): remote access, its devices and its network in one grouped form
/// (`RemoteAccessSection`; the form scrolls, so the Settings window never grows past the screen).
struct RemoteAccessPane: View {
    let host: HostScope
    @State private var remote = RemoteAccessFlow()

    var body: some View {
        RemoteAccessSection(host: host, flow: remote)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("remote-access-pane")
            // Status and devices: after that the daemon's `remote.status` and `devices` events keep them current.
            .task(id: host.ref) {
                try? await host.store.refreshRemote()
            }
            .task(id: host.ref) { await remote.monitor(store: host.store) }
            .alert("Something went wrong", isPresented: errorBinding) {
                Button("OK") { remote.dismissError() }
            } message: {
                Text(remote.errorMessage ?? "")
            }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { remote.errorMessage != nil }, set: { if !$0 { remote.dismissError() } })
    }
}
