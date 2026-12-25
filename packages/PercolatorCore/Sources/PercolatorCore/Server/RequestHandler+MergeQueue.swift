import Foundation
import PercolatorProtocol

/// `mergeQueue.*` (#1591, ADR 0061). Agents submit, look at and remove their own session's work; answering for the project,
/// resuming, updating the project folder and Archive When Landed are the person's alone (`PersonOnly.candidate`, and `allows` denies every tool).
extension RequestHandler {
    static let readOnlyAgentSubmit =
        "This agent's permission mode only reads, so it can't land work: ask the person, or switch modes first"

    func handleMergeQueue(_ request: Request, tool: ToolScope?) async throws -> Response {
        guard let mergeQueue else { return .failure(ProtocolError(code: .invalidRequest, message: "The merge queue isn't available")) }
        switch request {
        case .mergeQueueSubmit(let params):
            guard let tool else { return .failure(Self.onlyForTools(request)) }
            guard params.outcome == .done || params.outcome == .handoff else {
                throw ProtocolError(code: .invalidRequest, message: "The outcome is done, or handoff with its step")
            }
            let summary = SessionManager.reportSummary(params.summary)
            guard !summary.isEmpty else { throw ProtocolError(code: .invalidRequest, message: "A submission needs a summary") }
            // It runs commands and pushes outside the agent's own limits (ADR 0007).
            guard await !agentOnlyReads(tool) else { throw ProtocolError(code: .permissionDenied, message: Self.readOnlyAgentSubmit) }
            _ = try await mergeQueue.submit(MergeQueueSubmission(
                sessionID: params.sessionID, agentID: tool.agentID, verified: params.verified == true, verify: params.verify,
                outcome: MergeQueueOutcome(state: params.outcome, summary: summary)))
            return .mergeQueueTicket(try await mergeQueue.ticket(params.sessionID))
        case .mergeQueueStatus(let target):
            guard tool != nil else { return .failure(Self.onlyForTools(request)) }
            return .mergeQueueTicket(try await mergeQueue.ticket(target.sessionID))
        case .mergeQueueRemove(let params):
            try await mergeQueue.remove(session: params.sessionID, entryID: params.entryID)
            return .mergeQueueTicket(try await mergeQueue.ticket(params.sessionID))
        case .mergeQueueLog(let params):
            return .mergeQueueLog(try await mergeQueue.log(params))
        case .mergeQueuePause(let target):
            try await mergeQueue.pause(try await gitProject(target.projectID))
        case .mergeQueueResume(let target):
            try await mergeQueue.resume(try await gitProject(target.projectID))
        case .mergeQueueAnswerConsent(let params):
            _ = try await gitProject(params.projectID)
            try await mergeQueue.answerConsent(params)
        case .mergeQueueForgetConsent(let target):
            try await mergeQueue.forgetConsent(try await gitProject(target.projectID))
        case .mergeQueueSetArchiveWhenLanded(let params):
            try await mergeQueue.setArchiveWhenLanded(params)
        case .mergeQueueUpdateFolder(let params):
            try await mergeQueue.updateFolder(try await gitProject(params.projectID), force: params.force == true)
        default:
            return .failure(ProtocolError(code: .invalidRequest, message: "\(request.method) is not a merge queue request"))
        }
        return .accepted
    }

    /// The queue makes a project's row when it is first written: only for one that exists.
    private func gitProject(_ id: ProjectID) async throws -> ProjectID {
        guard let project = await store.project(id) else { throw ProtocolError(code: .notFound, message: "No such project \(id)") }
        guard project.isGitRepository else {
            throw ProtocolError(code: .invalidRequest, message: "\(project.name) isn't a git repository, so it has no merge queue")
        }
        return id
    }

    private static func onlyForTools(_ request: Request) -> ProtocolError {
        ProtocolError(code: .permissionDenied, message: "\(request.method) is only for an agent's tool")
    }
}
