import PercolatorClient
import PercolatorUI
import SwiftUI

/// Settings > Remote access for the picked host: the remote listener's section (`RemoteAccessSection`) on its own pane.
struct RemoteAccessPane: View {
    let host: HostScope
    @State private var remote = RemoteAccessFlow()

    var body: some View {
        // Scrolls instead of growing: a fixed-height stack's minimum height would make the Settings window grow past
        // the screen (its top went off-screen in the UI-test VM).
        ScrollView {
            RemoteAccessSection(host: host, flow: remote)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("remote-access-pane")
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
