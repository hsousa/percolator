import PercolatorProtocol

/// One project a remote resolved to, with the host it lives on.
public struct RemoteMatch: Hashable, Sendable {
    public let host: HostRef
    public let project: Project

    public init(host: HostRef, project: Project) {
        self.host = host
        self.project = project
    }
}

/// Where a remote leads (#1411): one project (use it), several (the person picks, every time; nothing remembered) or
/// none (offer Add Project on `addOn`; more than one host: the person picks the host first).
public enum RemoteResolution: Equatable, Sendable {
    case one(RemoteMatch)
    case several([RemoteMatch])
    case none(addOn: [HostRef])
}

/// THE client-side resolve rule over hosts (#1411): `ProjectResolver` per host, in the hosts' order (This Mac first).
/// A request from a host (`origin`) searches only that host and adds only there, so nothing on host A ever lands on
/// host B; a link with no host (`origin == nil`) searches every connected host. Pure.
public enum GitRemoteRoute {
    /// One host's projects, as its store mirrors them. Only connected hosts belong in the list.
    public struct HostProjects: Sendable {
        public let host: HostRef
        public let projects: [Project]

        public init(host: HostRef, projects: [Project]) {
            self.host = host
            self.projects = projects
        }
    }

    public static func resolve(_ key: RemoteKey, hosts: [HostProjects], origin: HostRef? = nil) -> RemoteResolution {
        let searched = origin.map { origin in hosts.filter { $0.host == origin } } ?? hosts
        let matches = searched.flatMap { host in ProjectResolver.matches(key, in: host.projects).map { RemoteMatch(host: host.host, project: $0) } }
        switch matches.count {
        case 0: return .none(addOn: origin.map { [$0] } ?? hosts.map(\.host))
        case 1: return .one(matches[0])
        default: return .several(matches)
        }
    }
}
