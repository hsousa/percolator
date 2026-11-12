import PercolatorClient
import PercolatorUI
import SwiftUI

/// The app shell (#430): a sessions sidebar and a detail pane. `NavigationSplitView` collapses to the sidebar at compact
/// width and splits at regular width, live (a foldable switches while open).
struct ShellView: View {
    let app: AppModel
    let hosts: HostsStore
    let flavor: AppFlavor

    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var sheet: Sheet?
    /// The pairing sheet while it is up, presented by its own `sheet(item:)` (one model per presentation: a new pairing
    /// starts fresh; SwiftUI keeps the dismissed one for the animation).
    @State private var pairing: PairingSheetModel?

    enum Sheet: String, Identifiable {
        case settings
        var id: String { rawValue }
    }

    var body: some View {
        NavigationSplitView {
            SessionsSidebar(hosts: hosts, pair: { showPairing() })
                .navigationTitle("Sessions")
                .toolbar { settingsItem }
        } detail: {
            ContentUnavailableView(
                "No session selected", systemImage: "sidebar.left", description: Text("Choose a session in the sidebar."))
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .settings: SettingsSheet(hosts: hosts, flavor: flavor)
            }
        }
        .sheet(item: $pairing) { model in
            PairMacSheet(model: model, flavor: flavor, scanLink: app.scanLink)
        }
        // A `percolator(-dev)://pair` link opened from elsewhere: the pairing sheet confirms it (never pairs by itself).
        .onOpenURL { url in
            showPairing()
            pairing?.open(url: url.absoluteString)
        }
    }

    /// The pairing sheet, over anything else up (Settings closes).
    private func showPairing() {
        sheet = nil
        if pairing == nil { pairing = app.makePairing(hosts: hosts, flavor: flavor) }
    }

    /// Bottom bar's leading edge at compact width (thumb reach; the trailing edge is kept for New Session, #439), the
    /// sidebar's header at regular width.
    @ToolbarContentBuilder private var settingsItem: some ToolbarContent {
        if sizeClass == .compact {
            ToolbarItem(placement: .bottomBar) { settingsButton }
            ToolbarSpacer(.flexible, placement: .bottomBar)
        } else {
            ToolbarItem(placement: .topBarTrailing) { settingsButton }
        }
    }

    private var settingsButton: some View {
        Button("Settings", systemImage: "gearshape") { sheet = .settings }
            .accessibilityIdentifier("shell.settings")
    }
}

struct SessionsSidebar: View {
    let hosts: HostsStore
    let pair: () -> Void

    var body: some View {
        if hosts.hosts.isEmpty {
            ContentUnavailableView {
                Label("Pair a Mac", systemImage: "macbook.and.iphone")
            } description: {
                Text("Sessions from the Macs you pair show up here.")
            } actions: {
                Button("Pair a Mac", systemImage: "qrcode.viewfinder", action: pair)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("sessions.pair")
            }
            // A container of its own: the id would otherwise replace the Pair button's.
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("sessions.empty")
        } else {
            // Placeholder until the sessions list (#434): one row per host.
            List {
                Section {
                    ForEach(hosts.hosts, id: \.ref) { HostRow(host: $0) }
                } header: {
                    Text("Hosts")
                } footer: {
                    Text("Each host's sessions will be listed here by project.")
                }
            }
            .accessibilityIdentifier("sessions.hosts")
        }
    }
}

struct HostRow: View {
    let host: HostConnection

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(host.name)
                status.font(.footnote).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: "desktopcomputer")
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sessions.host")
    }

    @ViewBuilder private var status: some View {
        switch host.summary {
        case .connected(let sessions):
            Label {
                Text("Connected · ^[\(sessions) session](inflect: true)")
            } icon: {
                Image(systemName: "circle.fill").foregroundStyle(.statusSuccess).imageScale(.small)
            }
        case .connecting:
            Label {
                Text("Connecting…")
            } icon: {
                ProgressView().controlSize(.mini)
            }
        case .needsAttention:
            Label {
                Text("Needs attention")
            } icon: {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.statusWaiting)
            }
        }
    }
}
