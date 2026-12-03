import Foundation
import PercolatorClient
import PercolatorProtocol

/// The iOS host settings page (#1099): who the host is and how it is reached, its projects (each opening its settings
/// page) and the host's feature sections only while connected, and whether it can be unpaired.
public struct HostSettingsPageModel: Equatable {
    public struct ProjectRow: Equatable, Identifiable, Sendable {
        public let id: ProjectID
        public let name: String
    }

    public let name: String
    public let dot: StatusDot
    /// The dot's word.
    public let status: String
    /// The route that last worked (else the first): "<host>[ · <network>]".
    public let route: String?
    /// The daemon's version while connected.
    public let version: String?
    /// The host's projects while connected, in name order.
    public let projects: [ProjectRow]
    /// Feature sections (#808, #1068) read the live host: only while connected.
    public let showsHostSections: Bool
    /// A registry host (never the demo, #485).
    public let canUnpair: Bool

    @MainActor public init(_ host: HostConnection) {
        name = host.name
        dot = HostButtonModel.dot(for: HostStateModel(host))
        status = dot.label
        route = host.remote.map { Self.route($0.lastGoodURL ?? $0.url) }
        if case .connected(let daemonVersion) = host.store.connection {
            version = daemonVersion
            projects = Self.rows(of: host.store.projects)
            showsHostSections = true
        } else {
            version = nil
            projects = []
            showsHostSections = false
        }
        canUnpair = host.remote != nil && !host.isDemo
    }

    public static func rows(of projects: [Project]) -> [ProjectRow] {
        projects
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { ProjectRow(id: $0.id, name: $0.name) }
    }

    /// "<host> · Local network" / "<host> · Tailscale"; any other route is just its host.
    public static func route(_ url: URL) -> String {
        let host = url.host() ?? url.absoluteString
        return switch RouteKind(url: url) {
        case .localNetwork: String(localized: "\(host) · Local network", bundle: #bundle)
        case .tailscale: String(localized: "\(host) · Tailscale", bundle: #bundle)
        case .other: host
        }
    }
}
