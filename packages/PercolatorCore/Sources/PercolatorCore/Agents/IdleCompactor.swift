import Foundation
import PercolatorProtocol

/// Per agent, the timer that compacts an idle conversation shortly before its prompt cache expires (#449), so the next
/// prompt rebuilds the cache for a small summary instead of the whole context. Mirrors Claude Code's interactive idle
/// compaction: only a turn whose requests used the 1 h cache TTL and left at least `minimumContextTokens` arms it, and it
/// fires at `fireFraction` of the TTL after that turn ended. Whether the compaction then runs is the handler's call
/// (`SessionManager.idleCompact`); the timer only says when.
actor IdleCompactor {
    typealias Handler = @Sendable (AgentID) async -> Void

    /// Claude Code's default threshold (`CLAUDE_CODE_IDLE_COMPACT_MIN_TOKENS`).
    static let minimumContextTokens = 200_000
    /// The 1 h prompt cache TTL, in seconds; a 5 min one expires before an idle compaction is worth it.
    static let minimumCacheTTL = 3600
    static let fireFraction = 0.9

    private let clock: any Clock<Duration>
    private let now: @Sendable () -> Date
    private var handler: Handler?
    private var timers: [AgentID: (token: UUID, task: Task<Void, Never>)] = [:]

    init(clock: any Clock<Duration>, now: @escaping @Sendable () -> Date) {
        self.clock = clock
        self.now = now
    }

    func setHandler(_ handler: Handler?) {
        self.handler = handler
    }

    /// The agents with a timer armed (tests).
    var armedAgents: Set<AgentID> { Set(timers.keys) }

    /// Why a turn's end armed no timer.
    enum NotArmed: Equatable, Sendable {
        /// The turn's replies wrote no 1 h cache (the TTL they wrote with, nil when unknown).
        case cacheTTL(Int?)
        /// Less than `minimumContextTokens` left (nil: no usage known).
        case context(Int?)
        /// The fire time (this date) passed already.
        case firePassed(Date)
    }

    /// What arming decided; its description is the log line (#757).
    enum Arming: Equatable, Sendable, CustomStringConvertible {
        case armed(firesAt: Date)
        case notArmed(NotArmed)

        var isArmed: Bool {
            if case .armed = self { true } else { false }
        }

        var description: String {
            let stamp = { (date: Date) in date.formatted(.iso8601) }
            switch self {
            case let .armed(fire): return "armed, fires at \(stamp(fire))"
            case .notArmed(.cacheTTL(nil)): return "not armed: no cache TTL (needs \(IdleCompactor.minimumCacheTTL) s)"
            case let .notArmed(.cacheTTL(ttl?)): return "not armed: cache TTL \(ttl) s (needs \(IdleCompactor.minimumCacheTTL) s)"
            case .notArmed(.context(nil)): return "not armed: no context usage (needs \(IdleCompactor.minimumContextTokens) tokens)"
            case let .notArmed(.context(used?)): return "not armed: context \(used) tokens (needs \(IdleCompactor.minimumContextTokens))"
            case let .notArmed(.firePassed(fire)): return "not armed: fire time \(stamp(fire)) already passed"
            }
        }
    }

    /// When a turn that ended at `endedAt` is compacted, or why it never is.
    static func plan(endedAt: Date, cacheTTL: Int?, contextTokens: Int?, now: Date) -> Arming {
        guard let cacheTTL, cacheTTL >= minimumCacheTTL else { return .notArmed(.cacheTTL(cacheTTL)) }
        guard let contextTokens, contextTokens >= minimumContextTokens else { return .notArmed(.context(contextTokens)) }
        let fire = endedAt.addingTimeInterval(Double(cacheTTL) * fireFraction)
        return fire > now ? .armed(firesAt: fire) : .notArmed(.firePassed(fire))
    }

    /// Replaces the agent's timer with one for a turn that ended at `endedAt`; a turn that doesn't qualify (`plan`) leaves
    /// none.
    @discardableResult
    func arm(_ agent: AgentID, endedAt: Date, cacheTTL: Int?, contextTokens: Int?) -> Arming {
        cancel(agent)
        let arming = Self.plan(endedAt: endedAt, cacheTTL: cacheTTL, contextTokens: contextTokens, now: now())
        guard case let .armed(fire) = arming else { return arming }
        let delay = Duration.milliseconds(Int64((fire.timeIntervalSince(now()) * 1000).rounded(.up)))
        let token = UUID()
        let clock = clock
        let task = Task { [weak self] in
            do { try await clock.sleep(for: delay) } catch { return }
            // Outside the actor: the handler starts a turn, whose start cancels this agent's timer (`cancel`).
            guard let handler = await self?.take(agent, token: token) else { return }
            await handler(agent)
        }
        timers[agent] = (token, task)
        return arming
    }

    func cancel(_ agent: AgentID) {
        timers.removeValue(forKey: agent)?.task.cancel()
    }

    func cancelAll() {
        for timer in timers.values { timer.task.cancel() }
        timers.removeAll()
    }

    /// The handler for a timer that is still the agent's current one (a replaced or cancelled one gets nil), which it drops.
    private func take(_ agent: AgentID, token: UUID) -> Handler? {
        guard timers[agent]?.token == token else { return nil }
        timers[agent] = nil
        return handler
    }
}
