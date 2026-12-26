import PercolatorClient
import PercolatorProtocol

/// A page of the Settings sheet's stack (#1099): a host's, or a project's (scoped to its host). New settings (#808,
/// #1068) add a `Section` to `HostSettingsPage`/`ProjectSettingsPage`; a route only for one too long for its page
/// (simulator services; a project's icon and colour; panels and a panel's page, #1429).
enum IOSSettingsRoute: Hashable {
    case host(HostRef)
    case project(HostRef, ProjectID)
    /// A project's name, colour and icon (#1583).
    case projectEditor(HostRef, ProjectID)
    case hostSimulatorServices(HostRef)
    case hostPanels(HostRef)
    case projectPanels(HostRef, ProjectID)
    /// A panel's page: a host or bundled one, a project's own, or a host one with a project's values (#1516).
    case panel(HostRef, PanelSettingsPresentation.Scope, name: String)
    case projectSimulatorServices(HostRef, ProjectID)

    /// The stack that shows this page: a project's sits on its host's (Back lands there).
    var path: [IOSSettingsRoute] {
        switch self {
        case .host: [self]
        case .project(let host, _), .hostSimulatorServices(let host): [.host(host), self]
        case .projectSimulatorServices(let host, let project), .projectPanels(let host, let project), .projectEditor(let host, let project):
            [.host(host), .project(host, project), self]
        case .hostPanels(let host): [.host(host), self]
        case .panel(let host, .project(let project), _), .panel(let host, .hostPanel(let project), _):
            [.host(host), .project(host, project), .projectPanels(host, project), self]
        case .panel(let host, .host, _): [.host(host), .hostPanels(host), self]
        }
    }

    var host: HostRef {
        switch self {
        case .host(let host), .project(let host, _), .hostSimulatorServices(let host), .projectSimulatorServices(let host, _),
             .hostPanels(let host), .projectPanels(let host, _), .projectEditor(let host, _), .panel(let host, _, _): host
        }
    }

    /// `path` up to the first page of a host not in `hosts` (unpaired or gone): it and everything above it leave.
    static func kept(_ path: [IOSSettingsRoute], hosts: Set<HostRef>) -> [IOSSettingsRoute] {
        Array(path.prefix { hosts.contains($0.host) })
    }
}
