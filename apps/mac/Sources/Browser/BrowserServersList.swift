import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// One dev server row (#257): the listening process, its port and what started it. Pure, so the label and ordering
/// rules are unit-tested (`BrowserServerRowTests`).
struct BrowserServerRow: Identifiable, Equatable {
    let port: Int
    let name: String
    let url: URL
    let sourceText: String

    var id: Int { port }
    var portText: String { ":\(port)" }
    var accessibilityID: String { "browser-server-\(port)" }

    /// One row per port, lowest port first (the daemon dedupes per process; two processes on one port, a wildcard and
    /// a loopback listener, still open the same `localhost` URL). Unparsable URLs fall back to `http://localhost:<port>`.
    static func rows(_ servers: [DiscoveredServer]) -> [BrowserServerRow] {
        var seen = Set<Int>()
        return servers
            .sorted { ($0.port, $0.processName) < ($1.port, $1.processName) }
            .filter { seen.insert($0.port).inserted }
            .compactMap { server in
                guard let url = URL(string: server.url) ?? URL(string: "http://localhost:\(server.port)") else { return nil }
                let name = server.processName.trimmingCharacters(in: .whitespacesAndNewlines)
                return BrowserServerRow(
                    port: server.port,
                    name: name.isEmpty ? String(localized: "Server") : name,
                    url: url,
                    sourceText: sourceText(server.source)
                )
            }
    }

    static func sourceText(_ source: ServerSource) -> String {
        switch source {
        case .terminal: String(localized: "Terminal")
        case .agent: String(localized: "Agent")
        }
    }
}

/// What a server list shows for a `PortsSession` state (#257). Pure (`BrowserServerRowTests`).
nonisolated enum BrowserServersContent: Equatable {
    /// No snapshot yet (or reconnecting with nothing to keep): "Looking for servers…".
    case loading
    /// The daemon says none: "No servers running".
    case empty
    case list

    /// Any servers → the list (reconnecting keeps the last one); none → loading until a snapshot arrives (no session yet,
    /// `.loading`, `.reconnecting`), else empty (`.live`, `.unavailable`).
    static func of(phase: PortsSession.Phase?, hasServers: Bool) -> Self {
        if hasServers { return .list }
        switch phase {
        case nil, .loading, .reconnecting: return .loading
        case .live, .unavailable: return .empty
        }
    }
}

/// "Looking for servers…" while the first snapshot is on its way.
struct BrowserServersLoading: View {
    var body: some View {
        Text("Looking for servers…")
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("browser-servers-loading")
    }
}

/// The session's dev servers as buttons (the empty tab's Servers section and the toolbar popover). A remote session's
/// servers open `localhost` on this Mac like any other (tunnelling is #259).
struct BrowserServersList: View {
    let servers: [DiscoveredServer]
    let open: (URL) -> Void

    var body: some View {
        ForEach(BrowserServerRow.rows(servers)) { row in
            Button { open(row.url) } label: {
                HStack(spacing: Spacing.m) {
                    Image(systemName: "server.rack").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: row.name).lineLimit(1)
                        Text(verbatim: "\(row.portText) · \(row.sourceText)")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(row.url.absoluteString)
            .accessibilityIdentifier(row.accessibilityID)
        }
    }
}

/// The toolbar's Dev servers popover: reads the shared `PortsSession` itself, so a ports push re-runs only this view,
/// never the whole tab. Nothing opens until a row is picked.
struct BrowserServersPopover: View {
    let ports: PortsSession?
    let open: (URL) -> Void

    var body: some View {
        let servers = ports?.servers ?? []
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text("Dev Servers")
                .font(.headline)
                .padding(.bottom, Spacing.xs)
            switch BrowserServersContent.of(phase: ports?.phase, hasServers: !servers.isEmpty) {
            case .loading:
                BrowserServersLoading()
            case .empty:
                Text("No servers running")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("browser-servers-empty")
            case .list:
                BrowserServersList(servers: servers, open: open)
            }
        }
        .padding(Spacing.l)
        .frame(minWidth: 220, alignment: .leading)
    }
}
