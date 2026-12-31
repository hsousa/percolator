import Foundation
import PercolatorProtocol

/// One-shot agent requests (split from `DaemonClient.swift` for SwiftLint's file length limit).
extension DaemonClient {
    /// Sends a prompt to `agent`; the answer arrives on its conversation stream.
    /// `declining` (#930): see `AgentPromptParams.declining`.
    /// `delivery` (#1512): see `AgentPromptParams.delivery`.
    public func prompt(
        _ text: String, attachments: [PromptAttachment] = [], declining: String? = nil, delivery: PromptDelivery? = nil, to agent: AgentID
    ) async throws {
        try await expectAccepted(.agentPrompt(AgentPromptParams(
            agentID: agent, text: text, attachments: attachments.isEmpty ? nil : attachments, declining: declining, delivery: delivery)))
    }

    public func interrupt(_ agent: AgentID) async throws {
        try await expectAccepted(.agentInterrupt(AgentTarget(agentID: agent)))
    }

    /// Answers a pending approval or question.
    public func respond(to requestID: String, decision: PermissionDecision, agent: AgentID) async throws {
        try await expectAccepted(.agentRespond(AgentRespondParams(agentID: agent, requestID: requestID, decision: decision)))
    }

    /// `/clear`: the agent starts a fresh Claude session in the same tab. Refused with `turnActive`,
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

    /// Results a snapshot or page left out (`ToolResult.leftOut`), whole. `remaining`: ids to ask for again.
    public func toolResults(agent: AgentID, ids: [String]) async throws -> AgentToolResults {
        switch try await request(.agentToolResults(AgentToolResultsParams(agentID: agent, toolUseIDs: ids))) {
        case .toolResults(let answer): return answer
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// Asks Claude to stop a background task. Accepted does not mean stopped: the task reports `stopped` itself.
    public func stopTask(agent: AgentID, taskID: String) async throws {
        try await expectAccepted(.taskStop(TaskStopParams(agentID: agent, taskID: taskID)))
    }

    /// Starts a queued prompt now; with `deliver` a running turn takes it instead of being interrupted.
    public func queueSendNow(agent: AgentID, id: String, deliver: Bool = false) async throws {
        try await expectAccepted(.agentQueueSendNow(QueuedPromptTarget(agentID: agent, id: id, deliver: deliver ? true : nil)))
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
