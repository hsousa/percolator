import PercolatorProtocol

/// A process a session started (terminal shell or agent process) and what to call it.
struct SessionRoot: Hashable, Sendable {
    var pid: Int32
    var source: ServerSource
}

enum PortAttribution {
    /// Assigns each listener to the session owning its nearest ancestor (or itself) that is a root. When the parent chain
    /// reaches no root (an orphan reparented to launchd, e.g. `npm run dev &` from an agent's bash), the listener's process
    /// group id, then its session id, is matched against the root pids instead (agents lead their own group, terminal shells
    /// their own session). Listeners matching none are dropped. Per session, sorted by port; sessions with no servers are absent.
    static func attribute(
        listeners: [Listener],
        tree: ProcessTree,
        roots: [SessionID: [SessionRoot]]
    ) -> [SessionID: [DiscoveredServer]] {
        // A pid under two sessions (or twice in one) goes to the lowest session id string, then the first root listed:
        // deterministic, not dictionary order.
        var owner: [Int32: (session: SessionID, source: ServerSource)] = [:]
        for (session, sessionRoots) in roots.sorted(by: { $0.key.description < $1.key.description }) {
            for root in sessionRoots where owner[root.pid] == nil { owner[root.pid] = (session, root.source) }
        }
        var result: [SessionID: [DiscoveredServer]] = [:]
        for listener in listeners {
            let fallback = [tree.group[listener.pid], tree.session[listener.pid]].lazy.compactMap { $0.flatMap { owner[$0] } }
            guard let match = tree.ancestry(of: listener.pid).lazy.compactMap({ owner[$0] }).first ?? fallback.first else {
                continue
            }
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
