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

    /// How long from `now` until a turn that ended at `endedAt` is compacted; nil when it never is (no 1 h TTL, too little
    /// context, or the fire time already passed).
    static func delay(endedAt: Date, cacheTTL: Int?, contextTokens: Int?, now: Date) -> Duration? {
        guard let cacheTTL, cacheTTL >= minimumCacheTTL, let contextTokens, contextTokens >= minimumContextTokens else { return nil }
        let remaining = endedAt.addingTimeInterval(Double(cacheTTL) * fireFraction).timeIntervalSince(now)
        guard remaining > 0 else { return nil }
        return .milliseconds(Int64((remaining * 1000).rounded(.up)))
    }

    /// Replaces the agent's timer with one for a turn that ended at `endedAt`; a turn that doesn't qualify (`delay`) leaves
    /// none. Returns whether one is armed.
    @discardableResult
    func arm(_ agent: AgentID, endedAt: Date, cacheTTL: Int?, contextTokens: Int?) -> Bool {
        cancel(agent)
        guard let delay = Self.delay(endedAt: endedAt, cacheTTL: cacheTTL, contextTokens: contextTokens, now: now()) else { return false }
        let token = UUID()
        let clock = clock
        let task = Task { [weak self] in
            do { try await clock.sleep(for: delay) } catch { return }
            // Outside the actor: the handler starts a turn, whose start cancels this agent's timer (`cancel`).
            guard let handler = await self?.take(agent, token: token) else { return }
            await handler(agent)
        }
        timers[agent] = (token, task)
        return true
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
