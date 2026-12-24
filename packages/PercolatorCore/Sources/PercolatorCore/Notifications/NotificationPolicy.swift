import Foundation
import PercolatorProtocol

/// Which session changes are host notifications (#177). Pure. A session absent from `previous` is baseline, never news;
/// archived sessions are skipped. Decided per agent (ADR 0056): each posts at most one per change, named by `agentID`; one
/// that starts to wait, or waits on another approval, posts only that, whatever the others wait on. `now` decides whether a limit is in force; an agent with one posts no
/// `finished` (the limit notice stands in for it, even when the limit came in an earlier change than the turn's end), and
/// neither does one whose turn ended with a task still running (`Agent.runningTasks`: the turn that task's end wakes posts
/// it). A turn that ends with its agent's `outcome` posts `reportedDone|Blocked|Failed|Handoff` (summary as `body`) instead
/// of `finished` (#698, #1120). A limit is its account's: agents sharing one post it once, as reached by the first and as
/// reset by the last. A limit that goes from set to cleared with no turn in between is a reset; it needs the limit to have
/// been in force at `previousAt` (when `previous` was recorded), the agent that carried it to still be in the session and
/// running no turn, and its `activeAt` not advanced since `previous` (even by a turn that started and ended in one change).
enum NotificationPolicy {
    static func notifications(
        from previous: [SessionID: Session], at previousAt: Date, to current: [SessionID: Session], now: Date,
        id: () -> String = { UUID().uuidString }
    ) -> [HostNotification] {
        var result: [HostNotification] = []
        for (sessionID, session) in current.sorted(by: { $0.key.description < $1.key.description }) where session.status != .archived {
            guard let before = previous[sessionID] else { continue }
            var limits = LimitNews(before: before, session: session, previousAt: previousAt, now: now)
            for agent in session.agents {
                let old = before.agents.first { $0.id == agent.id }
                if startsWaiting(agent, before: old) {
                    result.append(HostNotification(
                        id: id(), sessionID: sessionID, kind: .waiting, approval: approval(of: agent), agentID: agent.id))
                } else if let news = transition(from: old, to: agent, limits: &limits) {
                    result.append(HostNotification(
                        id: id(), sessionID: sessionID, kind: news.kind, limitKind: news.limit?.kind,
                        resetsAt: news.kind == .limitReached ? news.limit?.resetsAt : nil, body: news.body, agentID: agent.id))
                }
            }
        }
        return result
    }

    private struct News {
        var kind: NotificationKind
        var limit: AgentLimit?
        var body: String?
    }

    /// The agent starts waiting, or waits on another approval than before: the earlier one's actions are gone.
    private static func startsWaiting(_ agent: Agent, before old: Agent?) -> Bool {
        guard agent.turn == .waiting else { return false }
        guard let old, old.turn == .waiting else { return true }
        guard let pending = approval(of: agent) else { return false }
        return pending.request != approval(of: old)?.request
    }

    /// One agent's news; `old` nil = it was added since, with nothing to tell yet.
    private static func transition(from old: Agent?, to agent: Agent, limits: inout LimitNews) -> News? {
        // Before `finished`: a turn that ends on a limit also sets `unread`, and the limit is the news.
        if let limit = limits.reached(by: agent, before: old) { return News(kind: .limitReached, limit: limit) }
        // Before `finished`: a held unread (#747) let go as the process crashed comes with the stop, which is the news.
        if agent.lastExit != nil, old?.lastExit == nil { return News(kind: .stopped) }
        // The daemon holds `unread` back while a turn's background work runs (#747): once set, it is news.
        // #698: the agent's report for that turn replaces `finished` (never both).
        if agent.unread, old?.unread != true, agent.limit?.isActive(at: limits.now) != true {
            return News(kind: agent.outcome.map { reportKind($0.state) } ?? .finished, body: agent.outcome?.summary)
        }
        if let limit = limits.cleared(from: agent, before: old) { return News(kind: .limitReset, limit: limit) }
        return nil
    }

    /// The limits of one session's change, each account's told once.
    private struct LimitNews {
        /// Whose limit it is: agents on one account share it.
        private struct Login: Hashable {
            let provider: ProviderID
            let account: AccountID?

            init(_ agent: Agent) { (provider, account) = (agent.resolvedProvider, agent.accountID) }
        }

        let now: Date
        private let previousAt: Date
        private let creating: Bool
        private struct Reached: Hashable {
            let login: Login
            let kind: AgentLimit.Kind
        }
        /// Limits told already, before this change or in it. Per kind: a weekly limit after the session one is news.
        private var reached: Set<Reached>
        /// Logins some agent still shows a limit of, or whose reset this change told.
        private var limited: Set<Login>

        init(before: Session, session: Session, previousAt: Date, now: Date) {
            self.now = now
            self.previousAt = previousAt
            creating = session.status == .creating
            reached = Set(before.agents.compactMap { agent in
                guard let limit = agent.limit, limit.isActive(at: now) else { return nil }
                return Reached(login: Login(agent), kind: limit.kind)
            })
            limited = Set(session.agents.filter { $0.limit != nil }.map(Login.init))
        }

        mutating func reached(by agent: Agent, before old: Agent?) -> AgentLimit? {
            guard let limit = agent.limit, limit.isActive(at: now), old?.limit?.isActive(at: now) != true,
                  reached.insert(Reached(login: Login(agent), kind: limit.kind)).inserted else { return nil }
            return limit
        }

        /// The limit `agent` carried in force at `previousAt`, now cleared with no turn run in between (a turn clears it too).
        mutating func cleared(from agent: Agent, before old: Agent?) -> AgentLimit? {
            guard let old, let limit = old.limit, limit.isActive(at: previousAt), agent.limit == nil, agent.turn == nil, !creating,
                  agent.activeAt == old.activeAt, limited.insert(Login(agent)).inserted else { return nil }
            return limit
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

    /// The tool approval a waiting agent holds; nil otherwise (not waiting, nothing pending, or a question).
    private static func approval(of agent: Agent) -> HostNotificationApproval? {
        guard agent.turn == .waiting, let request = agent.pendingRequest, request.kind == .approval else { return nil }
        return HostNotificationApproval(agent: agent.id, request: request.requestID)
    }
}
