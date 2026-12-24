import Foundation
import os
import PercolatorProtocol

private let compactLogger = Logger(subsystem: "dev.percolator.daemon", category: "compact")

extension SessionManager {
    /// The prompt that follows a threshold compaction (`autoCompactIfLarge`), so the agent carries on from its summary (#905).
    static let compactContinuePrompt = "The conversation was just compacted. Continue the work from the summary."

    /// The prompt that follows an agent-requested compaction that named what comes `next` (#1333).
    static func compactFollowUpPrompt(next: String) -> String {
        "The conversation was just compacted. Next: \(next)"
    }

    /// What `agent.autoResumeOnLimit` sends when a usage limit resets (#912).
    static let limitResumePrompt = "The usage limit has reset. Continue where you left off."

    /// A usage limit with a known reset time passed and was cleared (#912, `agent.autoResumeOnLimit`): queues one continue
    /// prompt like any other. Not for a missing or archived session, a draining daemon, a newer limit, an agent
    /// that has a turn or prompts queued (the person already went on), or with the setting off.
    func resumeAfterLimit(_ agentID: AgentID, session sessionID: SessionID) async {
        guard !draining, !shuttingDown, let session = await store.session(sessionID), session.status != .archived,
              session.status != .missing, let agent = session.agents.first(where: { $0.id == agentID }),
              agent.limit == nil, let project = await store.project(session.projectID),
              await configs.config(for: project).autoResumeOnLimit else { return }
        guard await !agents.isInTurn(agentID), await agents.queue(of: agentID, in: session).isEmpty else { return }
        // A refusal (archived meanwhile, queue full) just means no resume: the person carries on by hand.
        let sent = (try? await prompt(
            AgentPromptParams(agentID: agentID, text: Self.limitResumePrompt), origin: nil, next: nil, byPerson: false)) != nil
        compactLogger.log("resume of \(agentID.local, privacy: .public) after its usage limit reset: \(sent ? "sent" : "refused", privacy: .public)")
    }

    /// How long after a threshold compaction the next may start: a compaction that leaves the context over the threshold
    /// must not make every following turn compact again.
    static let autoCompactCooldown: TimeInterval = 30 * 60

    /// A turn of `agentID` ended well (#905, `agent.autoCompactAfter`): when its context holds at least the threshold, queues
    /// a compaction like the agent's own `session_compact`. Not for a missing workspace, a limited account, a
    /// draining daemon, an agent with prompts queued (they run first) or within `autoCompactCooldown` of the last one.
    func autoCompactIfLarge(_ agentID: AgentID, in session: Session) async {
        guard !draining, session.status != .archived, session.status != .missing,
              let agent = session.agents.first(where: { $0.id == agentID }), agent.limit == nil,
              let used = agent.context?.usedTokens, let project = await store.project(session.projectID) else { return }
        let threshold = await configs.config(for: project).autoCompactAfter
        guard threshold > 0, used >= threshold else { return }
        if let last = autoCompactedAt[agentID], now().timeIntervalSince(last) < Self.autoCompactCooldown { return }
        guard await agents.queue(of: agentID, in: session).isEmpty else { return }
        // A finished agent (#1014) is not continued: a summary pass over its context buys nothing. A new prompt clears
        // the report (`.turnStarted`), so that turn's end compacts as usual. Blocked/failed ones are likely continued.
        if agent.outcome?.state == .done {
            compactLogger.log("auto-compaction of \(agentID.local, privacy: .public) at \(used) tokens skipped: reported done")
            return
        }
        if await judgeFinished(agentID, in: session) {
            compactLogger.log("auto-compaction of \(agentID.local, privacy: .public) at \(used) tokens skipped: its last message reads as done")
            return
        }
        autoCompactedAt[agentID] = now()
        // A refusal (a provider that can't compact) is the same as nothing queued: the next turn tries again after the cooldown.
        let queued = (try? await compactAgent(AgentCompactParams(agentID: agentID), automatic: true))?.queued ?? false
        compactLogger.log("auto-compaction of \(agentID.local, privacy: .public) at \(used) tokens: \(queued ? "queued" : "not queued", privacy: .public)")
    }

    /// Whether the outcome judge (#1014) reads the agent's final message as finished work, remembered for that message
    /// (`judgedFinished`, which idle compaction reads too). False without a judge, a message or a verdict, and when a turn
    /// started or a prompt queued while it judged (that one is not finished).
    func judgeFinished(_ agentID: AgentID, in session: Session) async -> Bool {
        guard let judge = outcomeJudge, let agent = session.agents.first(where: { $0.id == agentID }),
              let message = finalMessage(of: agentID) else { return false }
        if judgedFinished[agentID] == message.id { return true }
        let finished = await judge.isFinished(finalMessage: message.text, provider: agent.resolvedProvider, account: agent.accountID)
        guard finished == true, finalMessage(of: agentID)?.id == message.id, await !agents.isInTurn(agentID),
              await agents.queue(of: agentID, in: session).isEmpty else { return false }
        judgedFinished[agentID] = message.id
        return true
    }

    /// The agent's last main-thread assistant message with text, unless a person's message followed it (a turn that
    /// produced no reply yet).
    func finalMessage(of agentID: AgentID) -> (id: String, text: String)? {
        for item in conversationItems(agent: agentID).reversed() {
            switch item {
            case .user: return nil
            case let .assistant(message) where message.parentToolUseID == nil:
                let text = message.blocks.compactMap { block -> String? in
                    if case let .text(text) = block { text } else { nil }
                }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { return (message.id, text) }
            default: continue
            }
        }
        return nil
    }

    /// Whether the judge's last verdict on the agent (#1014) still holds: its final message is the one judged finished.
    func isJudgedFinished(_ agentID: AgentID) -> Bool {
        guard let judged = judgedFinished[agentID] else { return false }
        return finalMessage(of: agentID)?.id == judged
    }

    /// `agent.compact` (#905): queues the agent's compaction, a visible `/compact <focus>` turn, then the continue prompt,
    /// through the prompt queue: a running turn finishes first (never mid-turn), a failed or interrupted compaction pauses
    /// the queue before the follow-up (`next`, #1333; threshold compactions: the continue prompt), and an idle agent starts at
    /// once. Nothing is queued when the context is below
    /// `minTokens` or a compaction already waits; the answer says what the context holds either way.
    func compactAgent(_ params: AgentCompactParams, automatic: Bool = false) async throws -> AgentCompactResult {
        let trimmedNext = params.next?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedNext, trimmedNext.count > AgentCompactParams.maxNextLength {
            throw ProtocolError(code: .invalidRequest, message: "next is longer than \(AgentCompactParams.maxNextLength) characters")
        }
        if let focus = params.focus, focus.count > AgentCompactParams.maxFocusLength {
            throw ProtocolError(code: .invalidRequest, message: "The focus is longer than \(AgentCompactParams.maxFocusLength) characters")
        }
        if let minTokens = params.minTokens, minTokens < 0 {
            throw ProtocolError(code: .invalidRequest, message: "minTokens can't be negative")
        }
        guard let session = await store.session(containingAgent: params.agentID),
              let agent = session.agents.first(where: { $0.id == params.agentID }) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(params.agentID)")
        }
        guard let prompt = await agents.compactionPrompt(for: agent, focus: params.focus),
              let bare = await agents.bareCompactionPrompt(for: agent) else {
            throw ProtocolError(code: .invalidRequest, message: "This agent's provider can't compact its conversation")
        }
        let tokens = agent.context?.usedTokens
        if let minTokens = params.minTokens, let tokens, tokens < minTokens {
            return AgentCompactResult(queued: false, contextTokens: tokens, skipped: .small)
        }
        let queued = await agents.queue(of: params.agentID, in: session).items
        // The continue prompt waiting also means a compaction is under way (its own prompt already started as the turn).
        // Without `next` nothing waits behind the compaction, so a resend after it started finds the queue empty: the
        // running turn says it is under way.
        if await agents.isAgentCompacting(params.agentID) || queued.contains(where: {
            $0.origin != nil || $0.text == bare || $0.text.hasPrefix(bare + " ") || $0.text == Self.compactContinuePrompt
        }) {
            return AgentCompactResult(queued: false, contextTokens: tokens, skipped: .alreadyQueued)
        }
        if automatic {
            try await self.prompt(AgentPromptParams(agentID: params.agentID, text: prompt), origin: nil, next: nil, byPerson: false)
            // The compaction is in; if the continue prompt can't be queued (queue full) the agent just isn't told to go on.
            try? await self.prompt(
                AgentPromptParams(agentID: params.agentID, text: Self.compactContinuePrompt), origin: nil, next: nil, byPerson: false)
            return AgentCompactResult(queued: true, contextTokens: tokens)
        }
        // The agent asked (#1333): neither prompt is a user row; the compaction's notice says so and shows `next`. Without
        // `next` nothing follows and the agent goes idle.
        let next = trimmedNext?.isEmpty == false ? trimmedNext : nil
        try await self.prompt(AgentPromptParams(agentID: params.agentID, text: prompt), origin: .agentCompaction, next: next)
        if let next {
            // As above: a full queue just means the agent isn't told to go on.
            try? await self.prompt(
                AgentPromptParams(agentID: params.agentID, text: Self.compactFollowUpPrompt(next: next)), origin: .agentFollowUp, next: nil)
        }
        return AgentCompactResult(queued: true, contextTokens: tokens)
    }
}
