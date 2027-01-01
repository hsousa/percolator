import Foundation
import PercolatorProtocol

/// A link that waits for the hosts (#1709): which one it leads to isn't known before they answered.
public enum AppLink: Equatable, Sendable {
    case session(SessionID)
    case issue(WorkItem)
}

public enum AppLinkTarget: Equatable, Sendable {
    case show(HostSession)
    /// New Session on the issue, filled in and unsent.
    case start(WorkItem)
    /// No host has it.
    case nothing
}

/// Every known host's sessions as one list. A session's id names its host, but not uniquely (`HostID`): where one is comes from
/// the store that has it. Follows every session change: for a moment's read or an open issue page only.
@MainActor struct HostSessions {
    private(set) var sessions: [Session] = []
    /// On a host that isn't connected: as last seen.
    private(set) var offline: Set<SessionID> = []
    private var hosts: [SessionID: HostRef] = [:]

    init(_ store: HostsStore) {
        // Connected hosts first: one Mac reached twice shows as it is now.
        let known = store.hosts.filter { !$0.isDemo }.map { host in
            (host, isConnected: { if case .connected = host.store.connection { true } else { false } }())
        }
        for (host, isConnected) in known.filter(\.isConnected) + known.filter({ !$0.isConnected }) {
            for session in host.store.sessions where hosts[session.id] == nil {
                hosts[session.id] = host.ref
                sessions.append(session)
                if !isConnected { offline.insert(session.id) }
            }
        }
    }

    func session(on item: WorkItem) -> Session? { sessions.filter { $0.workItem?.isSameItem(as: item) == true }.onWorkItems.first }

    func target(_ id: SessionID) -> HostSession? { hosts[id].map { HostSession(host: $0, session: id) } }
}

extension HostsStore {
    /// Whether what the hosts said so far decides a link: none is on its first attempt. A remote that failed one (a Mac asleep)
    /// is not waited for, what it last had counts; This Mac is.
    public var linksSettled: Bool {
        hosts.allSatisfy { host in
            switch host.store.connection {
            case .connecting: host.isDemo
            case .reconnecting: host.ref != .local
            case .connected, .versionMismatch, .blocked, .stopped: true
            }
        }
    }

    /// Where `link` leads; nil: not known yet. `isSettled`: no host is still expected to answer.
    public func target(of link: AppLink, isSettled: Bool) -> AppLinkTarget? {
        let facts = HostSessions(self)
        switch link {
        case .session(let id):
            if let target = facts.target(id) { return .show(target) }
            return isSettled ? .nothing : nil
        case .issue(let item):
            if let target = facts.session(on: item).flatMap({ facts.target($0.id) }) { return .show(target) }
            return isSettled ? .start(item) : nil
        }
    }

    /// The host New Session opens on for an issue from outside: `window`'s when it has the repository's project, else the first
    /// that does, else `window`'s, where the person picks the project. Connected hosts only; nil: none.
    public func startHost(for item: WorkItem, window: HostRef) -> HostRef? {
        let connected = remoteRouteHosts
        let key = item.repository.flatMap { repository in URL(string: item.url)?.host().flatMap { RemoteKey(host: $0, path: repository) } }
        let matches = key.map { key in connected.filter { !ProjectResolver.matches(key, in: $0.projects).isEmpty }.map(\.host) } ?? []
        if matches.contains(window) { return window }
        return matches.first ?? (connected.contains { $0.host == window } ? window : connected.first?.host)
    }
}
