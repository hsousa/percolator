import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A browser tab with nothing loaded (#255, mock 2): the session's dev servers (#257), when any or while looking, then this project's
/// recent pages on this host, newest first. Reads the shared `PortsSession` itself, so a ports push re-runs only this
/// view, never the whole tab.
struct BrowserEmptyState: View {
    let ports: PortsSession?
    let entries: [BrowserRecents.Entry]
    let open: (URL) -> Void

    /// What the empty tab shows: the New Tab placeholder, or the sections that list something.
    nonisolated enum Layout: Equatable {
        case newTab
        case sections(servers: Bool, recent: Bool)
    }

    /// Pure: a section only when it lists something (servers: while still looking too); neither → the New Tab placeholder.
    nonisolated static func layout(servers: BrowserServersContent, hasRecents: Bool) -> Layout {
        let hasServers = servers != .empty
        return hasServers || hasRecents ? .sections(servers: hasServers, recent: hasRecents) : .newTab
    }

    var body: some View {
        let servers = ports?.servers ?? []
        let content = BrowserServersContent.of(phase: ports?.phase, hasServers: !servers.isEmpty)
        Group {
            switch Self.layout(servers: content, hasRecents: !entries.isEmpty) {
            case .newTab:
                ContentUnavailableView("New Tab", systemImage: "globe", description: Text("Enter an address or a search above."))
            case let .sections(showsServers, showsRecent):
                ScrollView {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        if showsServers {
                            Text("Servers")
                                .font(.headline)
                                .padding(.bottom, Spacing.xs)
                            if content == .loading {
                                BrowserServersLoading()
                            } else {
                                BrowserServersList(servers: servers, open: open)
                            }
                        }
                        if showsRecent {
                            Text("Recent")
                                .font(.headline)
                                .padding(.top, showsServers ? Spacing.l : 0)
                                .padding(.bottom, Spacing.xs)
                        }
                        ForEach(Array(entries.enumerated()), id: \.element.url) { index, entry in
                            Button {
                                if let url = URL(string: entry.url) { open(url) }
                            } label: {
                                HStack(spacing: Spacing.m) {
                                    Image(systemName: "globe").foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.title ?? BrowserURL.hostAndPort(entry.url) ?? entry.url).lineLimit(1)
                                        Text(BrowserURL.display(entry.url)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("browser-recent-\(index)")
                        }
                    }
                    .padding(Spacing.xl)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser-empty")
    }
}

/// A failed load (#255, mock 3): what went wrong and Try Again. The session's servers (#257) stay in the toolbar's
/// Dev servers popover.
struct BrowserFailureView: View {
    let failure: BrowserLoadFailure
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(failure.title, systemImage: "exclamationmark.triangle")
        } description: {
            if let detail = failure.detail { Text(detail) }
        } actions: {
            Button("Try Again", action: retry)
                .accessibilityIdentifier("browser-try-again")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser-error")
    }
}
