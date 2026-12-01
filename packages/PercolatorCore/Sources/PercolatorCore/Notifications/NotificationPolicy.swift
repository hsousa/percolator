import Foundation
import PercolatorProtocol

/// Which session changes are host notifications (#177). Pure. A session absent from `previous` is baseline, never news;
/// archived sessions are skipped. `now` decides whether a limit is in force; a session with one posts no `finished` (the
/// limit notice stands in for it, even when the limit came in an earlier change than the turn's end), and neither does one
/// whose turn ended with a task still running (`Agent.runningTasks`: the turn that task's end wakes posts it). A turn that
/// ends with the agent's `Session.outcome` posts `reportedDone|Blocked|Failed|Handoff` (summary as `body`) instead of `finished` (#698, #1120). A limit that goes
/// from set to cleared with no turn in between is a reset; it needs the limit to have been in force at `previousAt` (when
/// `previous` was recorded), the agent that carried it to still be in the session, the session not running a turn, and
/// its `lastActivityAt` not advanced since `previous` (a turn bumps it, even one that started and ended in one change).
enum NotificationPolicy {
    static func notifications(
        from previous: [SessionID: Session], at previousAt: Date, to current: [SessionID: Session], now: Date,
        id: () -> String = { UUID().uuidString }
    ) -> [HostNotification] {
        var result: [HostNotification] = []
        for (sessionID, session) in current.sorted(by: { $0.key.description < $1.key.description }) where session.status != .archived {
            guard let before = previous[sessionID] else { continue }
            if let kind = transition(from: before, at: previousAt, to: session, now: now) {
                result.append(make(kind, session: session, before: before, previousAt: previousAt, now: now, id: id()))
            }
        }
        return result
    }

    private static func transition(from before: Session, at previousAt: Date, to session: Session, now: Date) -> NotificationKind? {
        // A different approval while still waiting is news too: the earlier one's actions are gone.
        let pending = approval(in: session)
        let newApproval = session.status == .waiting && before.status == .waiting
            && pending != nil && pending?.request != approval(in: before)?.request
        if session.status == .waiting, before.status != .waiting || newApproval { return .waiting }
        // Before `finished`: a turn that ends on a limit also sets `unread`, and the limit is the news.
        if session.activeLimit(at: now) != nil, before.activeLimit(at: now) == nil { return .limitReached }
        // Before `finished`: a held unread (#747) let go as the process crashed comes with the stop, which is the news.
        if session.status == .stopped, before.status != .stopped { return .stopped }
        // The daemon holds `unread` back while a turn's background work runs (#747): once set, it is news.
        // #698: the agent's report for that turn replaces `finished` (never both).
        if session.unread, !before.unread, session.activeLimit(at: now) == nil {
            return session.outcome.map { reportKind($0.state) } ?? .finished
        }
        if clearedLimit(from: before, to: session, activeAt: previousAt) != nil { return .limitReset }
        return nil
    }

    private static func make(
        _ kind: NotificationKind, session: Session, before: Session, previousAt: Date, now: Date, id: String
    ) -> HostNotification {
        switch kind {
        case .waiting:
            return HostNotification(id: id, sessionID: session.id, kind: kind, approval: approval(in: session))
        case .limitReached:
            let limit = session.activeLimit(at: now)
            return HostNotification(id: id, sessionID: session.id, kind: kind, limitKind: limit?.kind, resetsAt: limit?.resetsAt)
        case .limitReset:
            let cleared = clearedLimit(from: before, to: session, activeAt: previousAt)
            return HostNotification(id: id, sessionID: session.id, kind: kind, limitKind: cleared?.kind)
        case .reportedDone, .reportedBlocked, .reportedFailed, .reportedHandoff:
            return HostNotification(id: id, sessionID: session.id, kind: kind, body: session.outcome?.summary)
        // `terminal`, `browserApproval` and `test` never come from a session transition (`HostNotifier.terminalNotification`,
        // #194; approvals #321; `push.test` #1131).
        case .finished, .stopped, .terminal, .browserApproval, .test:
            return HostNotification(id: id, sessionID: session.id, kind: kind)
        }
    }

    private static func reportKind(_ state: SessionOutcomeState) -> NotificationKind {
        switch state {
        case .done: .reportedDone
        case .blocked: .reportedBlocked
        case .failed: .reportedFailed
        case .handoff: .reportedHandoff
        }
    }

    /// A waiting session's first pending request (`Session.firstPendingRequest`) when it is a tool approval; nil otherwise
    /// (not waiting, nothing pending, or a question first).
    static func approval(in session: Session) -> HostNotificationApproval? {
        guard session.status == .waiting, let first = session.firstPendingRequest, first.request.kind == .approval else { return nil }
        return HostNotificationApproval(agent: first.agent, request: first.request.requestID)
    }

    private static func isTurnActive(_ status: SessionStatus) -> Bool {
        status == .running || status == .waiting || status == .creating
    }

    /// The limit an agent carried in force at `date`, now cleared, with that agent still in the session and no turn run in
    /// between (a turn clears the limit too, and bumps `lastActivityAt` at its start and end).
    private static func clearedLimit(from before: Session, to session: Session, activeAt date: Date) -> AgentLimit? {
        guard !isTurnActive(session.status), session.lastActivityAt <= before.lastActivityAt else { return nil }
        for old in before.agents {
            guard let limit = old.limit, limit.isActive(at: date) else { continue }
            if session.agents.contains(where: { $0.id == old.id && $0.limit == nil }) { return limit }
        }
        return nil
    }
}
