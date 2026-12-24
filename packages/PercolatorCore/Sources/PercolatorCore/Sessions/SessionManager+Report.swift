import Foundation
import PercolatorProtocol

extension SessionManager {
    /// `session.report` (#698, ADR 0012, 0056): stores the outcome of `agentID` (the calling tool's agent; nil: the session's
    /// only one, `invalidRequest` when it has several or none) as done/blocked/failed/handoff with its summary
    /// cut to one line of at most `SessionOutcome.maxSummaryLength` characters, published as one `session.upserted`. The
    /// agent's claim only: it never changes `SessionStatus`. The next turn start clears it (`AgentSupervisor`). Refused for
    /// an unknown (`notFound`) or archived session and for an empty summary (`invalidRequest`). An unconfirmed `done` (#1120)
    /// whose checkout still holds work (`pendingWork(of:)`) is refused `reportUnconfirmed`, nothing stored: the person
    /// would find the session marked finished with work left for them.
    public func reportSession(_ params: SessionReportParams, agent agentID: AgentID? = nil) async throws -> Session {
        let summary = Self.reportSummary(params.summary)
        guard !summary.isEmpty else { throw ProtocolError(code: .invalidRequest, message: "A report needs a summary") }
        guard let current = await store.session(params.sessionID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(params.sessionID)")
        }
        guard let reporter = agentID ?? current.soleAgent?.id else {
            throw ProtocolError(code: .invalidRequest, message: "\(current.name) has \(current.agents.count) agents; a report comes from one of them.")
        }
        guard current.agents.contains(where: { $0.id == reporter }) else {
            throw ProtocolError(code: .notFound, message: "No agent \(reporter) in session \(params.sessionID)")
        }
        guard current.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "The session is archived") }
        // An agent another one added shares that one's checkout, whose changes are not its own to answer for (#1454).
        let isAdded = current.agents.contains { $0.id == reporter && $0.addedBy != nil }
        if params.state == .done, params.confirm != true, !isAdded, let pending = await pendingWork(of: current), !pending.isEmpty {
            throw ProtocolError(code: .reportUnconfirmed, message: Self.unconfirmedMessage(pending, worktree: current.workspace != .root))
        }
        let outcome = SessionOutcome(state: params.state, summary: summary, at: now())
        let stored = try await storeReport(outcome, by: reporter, in: params.sessionID)
        await noteChildReported(outcome, by: reporter, in: stored)
        await noteReported(outcome.state, by: reporter, in: stored)
        return stored
    }

    /// Stores a report, or refuses it when the session was archived or lost the agent while git ran: a report nobody can
    /// see is never told to the parent, nor to its agent as stored.
    func storeReport(_ outcome: SessionOutcome, by agentID: AgentID, in sessionID: SessionID) async throws -> Session {
        let stored = try await store.updateSession(sessionID) { session in
            guard session.status != .archived, let index = session.agents.firstIndex(where: { $0.id == agentID }) else { return }
            session.agents[index].outcome = outcome
        }
        guard stored.status != .archived, stored.agents.contains(where: { $0.id == agentID }) else {
            throw ProtocolError(code: .invalidRequest, message: "Not stored: the session was archived or the agent closed meanwhile")
        }
        return stored
    }

    /// The session's checkout's uncommitted files and unlanded commits (`WorktreeService.pendingWork`); nil when there is
    /// nothing git can read: a non-git project, a folder that is gone, or any git failure (never a reason to refuse).
    func pendingWork(of session: Session) async -> PendingWork? {
        guard let project = await store.project(session.projectID), project.isGitRepository else { return nil }
        let workspace = session.workspace(in: project)
        guard FileManager.default.fileExists(atPath: workspace.path) else { return nil }
        let baseRef: String? = switch session.workspace {
        case .root: nil
        case let .worktree(_, _, stored, _): stored ?? "HEAD"
        }
        return try? await worktrees.pendingWork(
            workspace: workspace, repository: URL(fileURLWithPath: project.path, isDirectory: true), baseRef: baseRef
        )
    }

    /// "3 files uncommitted and 1 commit on neither the base branch nor a remote. Not stored: …" (a root names remotes only).
    static func unconfirmedMessage(_ pending: PendingWork, worktree: Bool) -> String {
        var parts: [String] = []
        if pending.uncommittedFiles > 0 {
            parts.append(pending.uncommittedFiles == 1 ? "1 file uncommitted" : "\(pending.uncommittedFiles) files uncommitted")
        }
        if pending.unlandedCommits > 0 {
            let commits = pending.unlandedCommits == 1 ? "1 commit" : "\(pending.unlandedCommits) commits"
            parts.append(worktree ? "\(commits) on neither the base branch nor a remote" : "\(commits) not pushed to a remote")
        }
        return parts.joined(separator: " and ")
            + ". Not stored: `done` means nothing is left for the person. If they act next (commit, land, review, try it), "
            + "report `handoff` naming that step; if this is the intended end, report `done` again with `confirm: true`."
    }

    /// Whitespace runs (newlines included) become one space; trimmed, cut at `SessionOutcome.maxSummaryLength`.
    static func reportSummary(_ text: String) -> String {
        let line = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return String(line.prefix(SessionOutcome.maxSummaryLength))
    }
}
