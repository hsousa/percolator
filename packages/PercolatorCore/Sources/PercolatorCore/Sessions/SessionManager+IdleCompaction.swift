import Foundation
import os
import PercolatorProtocol

private let idleLogger = Logger(subsystem: "dev.percolator.daemon", category: "idle-compaction")

/// Why an idle compaction (#449) didn't run.
enum IdleCompactionSkip: Equatable, Sendable {
    /// The agent or its session is gone, or the daemon is shutting down.
    case gone
    /// The daemon waits for idle agents to restart (#494): nothing new starts.
    case draining
    /// Another operation holds the session's guard: a prompt, a clear, an archive, … (never waited for).
    case busy
    /// `agent.idleCompaction` is false.
    case disabled
    /// Archived, or its workspace is missing.
    case unavailable
    case inTerminal
    case inTurn
    case noConversation
    /// Prompts wait in the agent's queue: they run first, on the warm cache.
    case queued
    /// The agent's provider has no idle compaction (`AgentProvider.idleCompactionPrompt`).
    case unsupported
    /// The agent's account hit a usage limit, or a window is at `IdleCompactionRules.usageCeiling` or more.
    case nearUsageLimit
    /// The turn couldn't start.
    case failed
}

/// What decides whether an idle agent is compacted when its timer fires (pure).
enum IdleCompactionRules {
    /// Housekeeping never spends the last of the person's quota.
    static let usageCeiling = 0.9

    static func skip(session: Session, agent: Agent, enabled: Bool, usage: AccountUsage?, now: Date) -> IdleCompactionSkip? {
        guard enabled else { return .disabled }
        guard session.status != .archived, session.status != .missing else { return .unavailable }
        guard agent.mode == .rendered else { return .inTerminal }
        guard agent.turn == nil else { return .inTurn }
        guard agent.conversationID != nil else { return .noConversation }
        guard agent.limit == nil else { return .nearUsageLimit }
        let windows = [usage?.fiveHour, usage?.sevenDay].compactMap(\.self)
        // A window that reset since it was recorded says nothing any more.
        if windows.contains(where: { $0.utilization >= usageCeiling && ($0.resetsAt.map { $0 > now } ?? true) }) { return .nearUsageLimit }
        return nil
    }
}

extension SessionManager {
    /// The agent's idle compaction timer fired (`IdleCompactor`): compacts its conversation as a housekeeping turn, unless
    /// something says not to (`IdleCompactionSkip`). Takes the session's guard without waiting (held: skipped), only for the
    /// start, like a prompt: a prompt sent while it runs queues behind it. Returns why it didn't run, nil when it started.
    @discardableResult
    func idleCompact(_ agentID: AgentID) async -> IdleCompactionSkip? {
        let skip = await startIdleCompaction(agentID)
        // Default level, which macOS keeps (#757): why a session wasn't compacted is asked about after the fact.
        if let skip {
            idleLogger.log("idle compaction of \(agentID.local, privacy: .public) skipped: \(String(describing: skip), privacy: .public)")
        } else {
            idleLogger.log("idle compaction of \(agentID.local, privacy: .public) started")
        }
        return skip
    }

    private func startIdleCompaction(_ agentID: AgentID) async -> IdleCompactionSkip? {
        guard !shuttingDown, let session = await store.session(containingAgent: agentID) else { return .gone }
        guard !draining else { return .draining }
        do { try await beginOperation(on: session.id) } catch { return .busy }
        // Like queue work: a prompt sent while the compaction launches waits for the guard (`claimForPrompt`) and then
        // queues behind it, instead of failing `sessionBusy` over something the person never asked for.
        queueOperations.insert(session.id)
        defer {
            queueOperations.remove(session.id)
            endOperation(on: session.id)
        }
        guard let current = await store.session(session.id), let project = await store.project(current.projectID),
              let agent = current.agents.first(where: { $0.id == agentID }) else { return .gone }
        let config = await configs.config(for: project)
        let usage = await store.usage[Account.usageKey(pin: current.accountID, provider: agent.resolvedProvider)]
        if let skip = IdleCompactionRules.skip(session: current, agent: agent, enabled: config.idleCompaction, usage: usage, now: now()) {
            return skip
        }
        guard await agents.hasIdleCompaction(agent) else { return .unsupported }
        if await agents.isInTurn(agentID) { return .inTurn }
        if await !agents.queue(of: agentID, in: current).isEmpty { return .queued }
        do {
            try await agents.startIdleCompaction(agent: agentID, in: current, project: project)
            return nil
        } catch {
            idleLogger.error("idle compaction of \(agentID.local, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return .failed
        }
    }
}
