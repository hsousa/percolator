import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// One dev server row (#257): the listening process, its port and what started it. Pure, so the label and ordering
/// rules are unit-tested (`BrowserServerRowTests`).
public struct BrowserServerRow: Identifiable, Equatable, Sendable {
    public let port: Int
    public let name: String
    public let url: URL
    public let sourceText: String

    public var id: Int { port }
    public var portText: String { ":\(port)" }
    public var accessibilityID: String { "browser-server-\(port)" }

    /// One row per port, lowest port first (the daemon dedupes per process; two processes on one port, a wildcard and
    /// a loopback listener, still open the same `localhost` URL). Unparsable URLs fall back to `http://localhost:<port>`.
    public static func rows(_ servers: [DiscoveredServer]) -> [BrowserServerRow] {
        var seen = Set<Int>()
        return servers
            .sorted { ($0.port, $0.processName) < ($1.port, $1.processName) }
            .filter { seen.insert($0.port).inserted }
            .compactMap { server in
                guard let url = URL(string: server.url) ?? URL(string: "http://localhost:\(server.port)") else { return nil }
                let name = server.processName.trimmingCharacters(in: .whitespacesAndNewlines)
                return BrowserServerRow(
                    port: server.port,
                    name: name.isEmpty ? String(localized: "Server", bundle: #bundle) : name,
                    url: url,
                    sourceText: sourceText(server.source)
                )
            }
    }

    public static func sourceText(_ source: ServerSource) -> String {
        switch source {
        case .terminal: String(localized: "Terminal", bundle: #bundle)
        case .agent: String(localized: "Agent", bundle: #bundle)
        }
    }
}

/// What a server list shows for a `PortsSession` state (#257). Pure (`BrowserServerRowTests`).
public nonisolated enum BrowserServersContent: Equatable {
    /// No snapshot yet (or reconnecting with nothing to keep): "Looking for servers…".
    case loading
    /// The daemon says none: "No servers running".
    case empty
    case list

    /// Any servers → the list (reconnecting keeps the last one); none → loading until a snapshot arrives (no session yet,
    /// `.loading`, `.reconnecting`), else empty (`.live`, `.unavailable`).
    public static func of(phase: PortsSession.Phase?, hasServers: Bool) -> Self {
        if hasServers { return .list }
        switch phase {
        case nil, .loading, .reconnecting: return .loading
        case .live, .unavailable: return .empty
        }
    }
}

/// "Looking for servers…" while the first snapshot is on its way.
public struct BrowserServersLoading: View {
    public init() {}

    public var body: some View {
        Text(String(localized: "Looking for servers…", bundle: #bundle))
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("browser-servers-loading")
    }
}

/// The session's dev servers as buttons (the empty tab's Servers section; the toolbar's popover draws menu rows). A remote session's
/// servers open on that host, like any other (#259).
public struct BrowserServersList: View {
    let servers: [DiscoveredServer]
    let open: (URL) -> Void

    public init(servers: [DiscoveredServer], open: @escaping (URL) -> Void) {
        self.servers = servers
        self.open = open
    }

    public var body: some View {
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
public struct BrowserServersPopover: View {
    let ports: PortsSession?
    let open: (URL) -> Void

    public init(ports: PortsSession?, open: @escaping (URL) -> Void) {
        self.ports = ports
        self.open = open
    }

    public var body: some View {
        let servers = ports?.servers ?? []
        PopoverMenu {
            MenuHeader(Text("Dev Servers", bundle: #bundle))
            switch BrowserServersContent.of(phase: ports?.phase, hasServers: !servers.isEmpty) {
            case .loading:
                BrowserServersLoading().modifier(Message())
            case .empty:
                Text(String(localized: "No servers running", bundle: #bundle))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("browser-servers-empty")
                    .modifier(Message())
            case .list:
                ForEach(BrowserServerRow.rows(servers)) { row in
                    Button { open(row.url) } label: {
                        MenuRowLabel(Text(verbatim: row.name), detail: Text(verbatim: "\(row.portText) · \(row.sourceText)"),
                                     systemImage: "server.rack")
                    }
                    .help(row.url.absoluteString)
                    .accessibilityIdentifier(row.accessibilityID)
                }
            }
        }
        .buttonStyle(.menuRow)
        .frame(minWidth: ContentWidth.serversPopover, alignment: .leading)
    }

    /// A line of text where the rows would be.
    private struct Message: ViewModifier {
        func body(content: Content) -> some View {
            content.menuInset().frame(minHeight: MenuMetrics.rowHeight)
        }
    }
}
