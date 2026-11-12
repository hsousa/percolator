import PercolatorProtocol

/// A process a session started (terminal shell or agent process) and what to call it.
struct SessionRoot: Hashable, Sendable {
    var pid: Int32
    var source: ServerSource
}

/// Which session root a process belongs to: its nearest ancestor (or itself) that is a root; when the parent chain reaches
/// no root (an orphan reparented to launchd, e.g. `npm run dev &` from an agent's bash), its process group id, then its
/// session id, matched against the root pids (agents lead their own group, terminal shells their own session).
struct SessionRootOwners {
    private var owner: [Int32: (session: SessionID, source: ServerSource)] = [:]

    /// A pid under two sessions (or twice in one) goes to the lowest session id string, then the first root listed:
    /// deterministic, not dictionary order.
    init(_ roots: [SessionID: [SessionRoot]]) {
        for (session, sessionRoots) in roots.sorted(by: { $0.key.description < $1.key.description }) {
            for root in sessionRoots where owner[root.pid] == nil { owner[root.pid] = (session, root.source) }
        }
    }

    func match(_ pid: Int32, in tree: ProcessTree) -> (session: SessionID, source: ServerSource)? {
        let fallback = [tree.group[pid], tree.session[pid]].lazy.compactMap { $0.flatMap { owner[$0] } }
        return tree.ancestry(of: pid).lazy.compactMap({ owner[$0] }).first ?? fallback.first
    }
}

enum PortAttribution {
    /// Assigns each listener to the session owning it (`SessionRootOwners`). Listeners matching none are dropped. Per
    /// session, sorted by port; sessions with no servers are absent.
    static func attribute(
        listeners: [Listener],
        tree: ProcessTree,
        roots: [SessionID: [SessionRoot]]
    ) -> [SessionID: [DiscoveredServer]] {
        let owners = SessionRootOwners(roots)
        var result: [SessionID: [DiscoveredServer]] = [:]
        for listener in listeners {
            guard let match = owners.match(listener.pid, in: tree) else { continue }
            result[match.session, default: []].append(
                DiscoveredServer(
                    port: listener.port,
                    url: "http://localhost:\(listener.port)",
                    processName: listener.command,
                    pid: listener.pid,
                    source: match.source
                )
            )
        }
        return result.mapValues { $0.sorted { ($0.port, $0.pid) < ($1.port, $1.pid) } }
    }
}
