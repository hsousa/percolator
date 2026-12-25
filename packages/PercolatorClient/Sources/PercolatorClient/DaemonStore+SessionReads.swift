import Foundation
import PercolatorProtocol

/// The session reads besides `sessionsByID` and `session(_:)` (#627, #636): each wakes its readers only when the keys
/// `applySessions` announces for it move.
extension DaemonStore {
    /// Every session; a reader of this follows every change to any session.
    public var sessionsByID: [SessionID: Session] {
        access(keyPath: \.sessionsByID)
        return sessionStore
    }

    /// One session; a reader is woken only when this session (added, removed or changed) is.
    public func session(_ id: SessionID) -> Session? {
        access(keyPath: \.[observedSession: id])
        return sessionStore[id]
    }

    /// A key per session id for the registrar (`applySessions` announces it); never read directly.
    subscript(observedSession id: SessionID) -> Session? { sessionStore[id] }

    /// Sessions by creation time (the daemon's order).
    public var sessions: [Session] {
        access(keyPath: \.sessionsByID)
        return sessionOrder.sessions
    }

    /// The sessions for building a `SidebarModel`: the same list as `sessions`, but a reader is woken only by a change
    /// that alters that model (a row shown, its order or a displayed field), not by every session update. The sidebar
    /// lists live sessions only, so an archived session's edits (rename, activity) don't wake it: anything showing
    /// archived sessions (`ProjectPageModel`) reads `sessions` instead.
    public var sidebarSessions: [Session] {
        access(keyPath: \.sidebarSessions)
        return sessionOrder.sessions
    }

    // Narrow reads (#636): each wakes its readers only when its own value changes (`applySessions`), never on a change
    // that leaves it alone (a context-usage tick wakes none of them).

    /// An agent's context usage (#630), current with `agent.context` (its session's `Agent.context` may lag); wakes only
    /// when this agent's value changes. Nil: none reported, or no session has the agent.
    public func context(ofAgent id: AgentID) -> ContextUsage? {
        agentContexts[id]
    }

    /// Which sessions exist; wakes only when one is added or removed.
    public var sessionIDs: Set<SessionID> {
        access(keyPath: \.sessionIDs)
        return Set(sessionStore.keys)
    }

    /// Every agent of every session; wakes when an agent is added, removed or switches provider.
    public var agentIDs: Set<AgentID> {
        access(keyPath: \.agentIDs)
        return Set(projections.agents.values.values.flatMap(\.keys))
    }

    /// The provider an agent runs on (`Agent.resolvedProvider`); nil for an agent no session has. Wakes like `agentIDs`.
    public func provider(ofAgent id: AgentID) -> ProviderID? {
        access(keyPath: \.agentIDs)
        for agents in projections.agents.values.values {
            if let provider = agents[id] { return provider }
        }
        return nil
    }

    /// What each live session's badge depends on; wakes when a status, unread mark or limit changes.
    public var sessionBadges: [SessionID: SessionBadgeFacts] {
        access(keyPath: \.sessionBadges)
        return projections.badges.values
    }

    /// `sessionBadges` with the work held for the person's approval; also wakes when a hold starts or ends.
    var badgesWithLandings: [SessionBadgeFacts] {
        let held = landingApprovals
        return sessionBadges.map { id, facts in
            var facts = facts
            facts.awaitsLandingApproval = held.contains(id)
            return facts
        }
    }

    /// What the notification controller follows of each session; wakes on membership, an agent's unread mark or its request.
    public var notificationFacts: [SessionID: SessionNotificationFacts] {
        access(keyPath: \.notificationFacts)
        return projections.notifications.values
    }

    /// Live sessions waiting on the person: a pending request, as the host counts them for
    /// its pushes (#1129: the phone's badge). Wakes when a live session's pending state or live membership changes.
    public var needsYouCount: Int {
        access(keyPath: \.needsYouCount)
        return projections.needsYou.values.count { $0.value }
    }

    /// The archived sessions (no order); wakes when one changes, or a session is archived, restored or removed.
    public var archivedSessions: [Session] {
        access(keyPath: \.archivedSessions)
        return Array(projections.archived.values.values)
    }

    /// The archived sessions' projects; wakes only when a session is archived or restored or an archived one is removed,
    /// never on an archived session's edits (#1381: what a window follows to leave a session archived elsewhere).
    public var archivedSessionProjects: [SessionID: ProjectID] {
        access(keyPath: \.archivedSessionProjects)
        return projections.archivedProjects.values
    }

    /// Whether `selection` can still be shown (#367): a session that exists and is not archived, a listed project.
    /// `archived` counts as archived whatever the mirror says (an archive's answer may precede its upsert).
    public func isLive(_ selection: SceneSelection, archived: SessionID? = nil) -> Bool {
        switch selection {
        case .session(let id): id != archived && session(id).map { $0.status != .archived } == true
        case .project(let id): projects.contains { $0.id == id }
        }
    }

    /// Each session's name and whether it is still pending (#233: a title typing in); wakes on a rename or a pending
    /// mark changing, and on membership.
    public var sessionNames: [SessionID: SessionNameFacts] {
        access(keyPath: \.sessionNames)
        return projections.names.values
    }

    /// `project`'s root sessions (any status, #893: the Disk section names the project folder by them); wakes only when
    /// a root session comes or goes.
    public func rootSessionIDs(in project: ProjectID) -> Set<SessionID> {
        access(keyPath: \.rootSessions)
        return Set(projections.roots.values.filter { $0.value == project }.map(\.key))
    }

    /// The observation key `rootSessionIDs(in:)` reads.
    var rootSessions: [SessionID: ProjectID] { projections.roots.values }
}
