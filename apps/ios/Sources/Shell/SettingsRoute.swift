import PercolatorClient
import PercolatorProtocol

/// A page of the Settings sheet's stack (#1099): a host's, or a project's (scoped to its host). New settings (#808,
/// #1068) add a `Section` to `HostSettingsPage`/`ProjectSettingsPage`; a route only for one too long for its page
/// (simulator services).
enum IOSSettingsRoute: Hashable {
    case host(HostRef)
    case project(HostRef, ProjectID)
    case hostSimulatorServices(HostRef)
    case projectSimulatorServices(HostRef, ProjectID)

    /// The stack that shows this page: a project's sits on its host's (Back lands there).
    var path: [IOSSettingsRoute] {
        switch self {
        case .host: [self]
        case .project(let host, _), .hostSimulatorServices(let host): [.host(host), self]
        case .projectSimulatorServices(let host, let project): [.host(host), .project(host, project), self]
        }
    }

    var host: HostRef {
        switch self {
        case .host(let host), .project(let host, _), .hostSimulatorServices(let host), .projectSimulatorServices(let host, _): host
        }
    }

    /// `path` up to the first page of a host not in `hosts` (unpaired or gone): it and everything above it leave.
    static func kept(_ path: [IOSSettingsRoute], hosts: Set<HostRef>) -> [IOSSettingsRoute] {
        Array(path.prefix { hosts.contains($0.host) })
    }
}
