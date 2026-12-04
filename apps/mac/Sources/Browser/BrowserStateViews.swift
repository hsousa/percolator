import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A browser tab with nothing loaded (#255, #320): the session's dev servers (#257), when any or while looking, else the
/// New Tab placeholder. On a remote host the list is that host's ports; opening one navigates the daemon tab. Reads the
/// shared `PortsSession` itself, so a ports push re-runs only this view, never the whole tab.
struct BrowserEmptyState: View {
    let ports: PortsSession?
    let open: (URL) -> Void

    /// What the empty tab shows: the New Tab placeholder, or the servers section.
    nonisolated enum Layout: Equatable {
        case newTab
        case servers
    }

    /// Pure: the servers section only when it lists something (or is still looking); else the New Tab placeholder.
    nonisolated static func layout(servers: BrowserServersContent) -> Layout {
        servers == .empty ? .newTab : .servers
    }

    var body: some View {
        let servers = ports?.servers ?? []
        let content = BrowserServersContent.of(phase: ports?.phase, hasServers: !servers.isEmpty)
        Group {
            switch Self.layout(servers: content) {
            case .newTab:
                ContentUnavailableView("New Tab", systemImage: "globe", description: Text("Enter an address or a search above."))
                    .emptyStateFill()
            case .servers:
                ScrollView {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text("Servers")
                            .font(.headline)
                            .padding(.bottom, Spacing.xs)
                        if content == .loading {
                            BrowserServersLoading()
                        } else {
                            BrowserServersList(servers: servers, open: open)
                        }
                    }
                    .padding(Spacing.xl)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser-empty")
    }
}
