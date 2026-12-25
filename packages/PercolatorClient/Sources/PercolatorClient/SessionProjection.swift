import Foundation
import PercolatorProtocol

/// One value per session the store keeps beside its sessions (#636), written only by `DaemonStore.applySessions` for
/// the sessions a write changed. A reader of a projection is woken only when one of its values changes, not by every
/// session update (a context-usage tick changes none of them).
struct SessionProjection<Value: Equatable> {
    typealias Update = (id: SessionID, value: Value?)

    /// The session's value; nil leaves the session out.
    private let derive: (Session) -> Value?
    private(set) var values: [SessionID: Value] = [:]

    init(_ derive: @escaping (Session) -> Value?) { self.derive = derive }

    /// The entries `changed` moves (nil removes), computed without writing: the store announces the change first.
    func updates(_ changed: [(old: Session?, new: Session?)]) -> [Update] {
        changed.compactMap { change in
            guard let id = change.new?.id ?? change.old?.id else { return nil }
            let value = change.new.flatMap(derive)
            return values[id] == value ? nil : (id, value)
        }
    }

    mutating func apply(_ updates: [Update]) {
        for update in updates { values[update.id] = update.value }
    }
}

/// What a live session's sidebar badge depends on: `HostConnection.activity` counts from these, at read time (a limit
/// expires with the clock, not with an upsert).
public struct SessionBadgeFacts: Equatable, Sendable {
    /// What places it in a space (`HostActivity.bySpace`).
    public let projectID: ProjectID
    public let status: SessionStatus
    public let unread: Bool
    /// Every agent's limit, in agent order (`Session.activeLimit(at:)` picks the first active one).
    public let limits: [AgentLimit]
    /// Its work waits for the person to approve landing it (`DaemonStore.landingApprovals`), which the session doesn't know.
    public var awaitsLandingApproval = false

    public init(_ session: Session) {
        projectID = session.projectID
        status = session.status
        unread = session.unread
        limits = session.agents.compactMap(\.limit)
    }

    /// The badge the sidebar shows for the session at `now`.
    public func badge(at now: Date) -> SidebarModel.Badge {
        SidebarModel.badge(for: status, unread: unread, limit: limits.first { $0.isActive(at: now) }, now: now)
    }
}

/// What the notification controller follows of a session: which sessions and agents exist (a gone one's notifications go)
/// and, per agent, its unread mark (a shown agent is marked seen) and the request it waits on, approval or question (an
/// answered one's banner goes).
public struct SessionNotificationFacts: Equatable, Sendable {
    public struct AgentFacts: Equatable, Sendable {
        public let id: AgentID
        public let unread: Bool
        public let pendingRequestID: String?
    }

    public let agents: [AgentFacts]

    public init(_ session: Session) {
        agents = session.agents.map { AgentFacts(id: $0.id, unread: $0.unread, pendingRequestID: $0.pendingRequest?.requestID) }
    }
}

/// What a session's title shows (#233): its name, and whether the daemon is still choosing it (`Session.namePending`).
public struct SessionNameFacts: Equatable, Sendable {
    public let name: String
    public let pending: Bool

    public init(name: String, pending: Bool) {
        self.name = name
        self.pending = pending
    }

    public init(_ session: Session) {
        self.init(name: session.name, pending: session.namePending ?? false)
    }
}

/// The store's projections (#636), moved together by `DaemonStore.applySessions`: `updates` first (the store announces
/// the keys whose projection moved), `apply` after.
struct SessionProjections {
    struct Pending {
        let agents: [SessionProjection<[AgentID: ProviderID]>.Update]
        let badges: [SessionProjection<SessionBadgeFacts>.Update]
        let notifications: [SessionProjection<SessionNotificationFacts>.Update]
        let archived: [SessionProjection<Session>.Update]
        let archivedProjects: [SessionProjection<ProjectID>.Update]
        let names: [SessionProjection<SessionNameFacts>.Update]
        let roots: [SessionProjection<ProjectID>.Update]
        let needsYou: [SessionProjection<Bool>.Update]
    }

    /// Each session's agents and the provider each runs on; closed ones too, which can come back (ADR 0056).
    private(set) var agents = SessionProjection<[AgentID: ProviderID]> { session in
        Dictionary(session.ownedAgents.map { ($0.id, $0.resolvedProvider) }, uniquingKeysWith: { first, _ in first })
    }
    /// Live sessions only.
    private(set) var badges = SessionProjection<SessionBadgeFacts> { $0.status == .archived ? nil : SessionBadgeFacts($0) }
    private(set) var notifications = SessionProjection<SessionNotificationFacts> { SessionNotificationFacts($0) }
    /// Archived sessions only.
    private(set) var archived = SessionProjection<Session> { $0.status == .archived ? $0 : nil }
    /// Archived sessions only, by their project: moves only on an archive, a restore or a removal (#1381).
    private(set) var archivedProjects = SessionProjection<ProjectID> { $0.status == .archived ? $0.projectID : nil }
    private(set) var names = SessionProjection<SessionNameFacts> { SessionNameFacts($0) }
    /// Root sessions only, by their project (any status).
    private(set) var roots = SessionProjection<ProjectID> { $0.workspace == .root ? $0.projectID : nil }
    /// Live sessions only: whether one has a pending request (#1129: the needs-you count).
    private(set) var needsYou = SessionProjection<Bool> { $0.status == .archived ? nil : $0.firstPendingRequest != nil }

    func updates(_ changed: [(old: Session?, new: Session?)]) -> Pending {
        Pending(
            agents: agents.updates(changed), badges: badges.updates(changed),
            notifications: notifications.updates(changed), archived: archived.updates(changed),
            archivedProjects: archivedProjects.updates(changed),
            names: names.updates(changed), roots: roots.updates(changed), needsYou: needsYou.updates(changed))
    }

    mutating func apply(_ pending: Pending) {
        agents.apply(pending.agents)
        badges.apply(pending.badges)
        notifications.apply(pending.notifications)
        archived.apply(pending.archived)
        archivedProjects.apply(pending.archivedProjects)
        names.apply(pending.names)
        roots.apply(pending.roots)
        needsYou.apply(pending.needsYou)
    }
}
