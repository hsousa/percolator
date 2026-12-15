import PercolatorProtocol

extension HostsStore {
    /// What `GitRemoteRoute.resolve` searches (#1411): each connected host's projects, This Mac first; the demo host never.
    public var remoteRouteHosts: [GitRemoteRoute.HostProjects] {
        hosts.compactMap { host in
            guard !host.isDemo, case .connected = host.store.connection else { return nil }
            return GitRemoteRoute.HostProjects(host: host.ref, projects: host.store.projects)
        }
    }

    /// No host is still connecting or reconnecting (after wake, a lost link, an iOS background park): a pending remote
    /// link can resolve (`PendingRoutes.takeRemote`); `remoteWait` bounds the wait for one that never comes back.
    public var hostsSettled: Bool {
        hosts.allSatisfy { host in
            switch host.store.connection {
            case .connecting, .reconnecting: host.isDemo
            case .connected, .versionMismatch, .blocked, .stopped: true
            }
        }
    }
}
