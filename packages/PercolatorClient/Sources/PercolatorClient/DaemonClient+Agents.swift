import Foundation
import PercolatorProtocol

/// One-shot agent requests (split from `DaemonClient.swift` for SwiftLint's file length limit).
extension DaemonClient {
    /// Sends a prompt to `agent`; the answer arrives on its conversation stream.
    /// `declining` (#930): see `AgentPromptParams.declining`.
    public func prompt(_ text: String, attachments: [PromptAttachment] = [], declining: String? = nil, to agent: AgentID) async throws {
        try await expectAccepted(.agentPrompt(AgentPromptParams(
            agentID: agent, text: text, attachments: attachments.isEmpty ? nil : attachments, declining: declining)))
    }

    public func interrupt(_ agent: AgentID) async throws {
        try await expectAccepted(.agentInterrupt(AgentTarget(agentID: agent)))
    }

    /// Answers a pending approval or question.
    public func respond(to requestID: String, decision: PermissionDecision, agent: AgentID) async throws {
        try await expectAccepted(.agentRespond(AgentRespondParams(agentID: agent, requestID: requestID, decision: decision)))
    }

    /// Moves `agent`'s conversation into a terminal running `claude --resume`. Fails with `turnActive` while a turn runs
    /// unless `interrupt` is true (which ends the turn).
    public func openInTerminal(agent: AgentID, interrupt: Bool, cols: UInt16, rows: UInt16) async throws -> TerminalInfo {
        switch try await request(.agentOpenInTerminal(OpenInTerminalParams(agentID: agent, interrupt: interrupt, cols: cols, rows: rows))) {
        case .terminal(let info): return info
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// Ends the hand-off: the terminal goes away and the agent is rendered again.
    public func returnToRendered(agent: AgentID) async throws -> Session {
        switch try await request(.agentReturnToRendered(AgentTarget(agentID: agent))) {
        case .session(let session): return session
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// `/clear`: the agent starts a fresh Claude session in the same tab. Refused with `inTerminal`, `turnActive`,
    /// `invalidRequest` or `sessionBusy`; answers the agent as it is now (no Claude session id).
    public func clearAgent(agent: AgentID) async throws -> Agent {
        switch try await request(.agentClear(AgentTarget(agentID: agent))) {
        case .agent(let agent): return agent
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// One page of `agent`'s older conversation: up to `limit` items (nil: the daemon's default) ending just before absolute
    /// index `before` (pass `Conversation.baseIndex`). The daemon also cuts pages to its byte budget; `hasMore` says older
    /// items remain.
    public func history(agent: AgentID, before: Int, limit: Int? = nil) async throws -> AgentHistoryPage {
        switch try await request(.agentHistory(AgentHistoryParams(agentID: agent, before: before, limit: limit))) {
        case .history(let page): return page
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// Asks Claude to stop a background task. Accepted does not mean stopped: the task reports `stopped` itself.
    public func stopTask(agent: AgentID, taskID: String) async throws {
        try await expectAccepted(.taskStop(TaskStopParams(agentID: agent, taskID: taskID)))
    }

    /// Starts a queued prompt now.
    public func queueSendNow(agent: AgentID, id: String) async throws {
        try await expectAccepted(.agentQueueSendNow(QueuedPromptTarget(agentID: agent, id: id)))
    }

    /// Drops a queued prompt.
    public func queueCancel(agent: AgentID, id: String) async throws {
        try await expectAccepted(.agentQueueCancel(QueuedPromptTarget(agentID: agent, id: id)))
    }

    /// Removes a queued prompt and returns its text and attachments.
    public func queueTake(agent: AgentID, id: String) async throws -> QueueTaken {
        switch try await request(.agentQueueTake(QueuedPromptTarget(agentID: agent, id: id))) {
        case .queueTaken(let taken): return taken
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// A background command's output: the tail without an `offset`, else the bytes from there (see `TaskOutput`).
    public func taskOutput(agent: AgentID, taskID: String, offset: Int? = nil) async throws -> TaskOutput {
        switch try await request(.taskOutput(TaskOutputParams(agentID: agent, taskID: taskID, offset: offset))) {
        case .taskOutput(let output): return output
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }
}
