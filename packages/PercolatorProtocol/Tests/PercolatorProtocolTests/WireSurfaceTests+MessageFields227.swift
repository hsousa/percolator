import Foundation
@testable import PercolatorProtocol

/// Version 227's message field pins (#1454): 226's plus what an agent needs to add, list and name agents of its session.
extension WireSurfaceTests {
    static let messageFieldSurfaces227: [String: [String]] = messageFieldSurfaces226.merging([
        "SessionSpawnParams": ["asAgent", "base", "completion", "effort", "model", "projectID", "projectRoot", "prompt", "provider", "sessionID"],
        "SpawnPlanDraftItem": ["asAgent", "model", "projectID", "projectRoot", "provider", "purpose", "title"],
        "SessionDigest": ["agents", "effort", "git", "id", "isChild", "model", "name", "outcome", "projectID", "projectName", "status"],
        "AgentDigest": ["id", "isAddedByCaller", "isCaller", "name", "outcome", "provider", "turn"],
        "SessionCreated": ["agentID", "promptError", "session"],
        "SpawnWorkspaceKind": ["root", "session", "worktree"],
    ]) { $1 }

    /// The keys of 227's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields227() throws -> [String: [String]] {
        let host = HostID(rawValue: "h")
        let (id, agent, project) = (SessionID(host: host, local: "s"), AgentID(host: host, local: "a"), ProjectID(host: host, local: "p"))
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let outcome = SessionOutcome(state: .done, summary: "s", at: Date(timeIntervalSince1970: 0))
        let digest = AgentDigest(id: agent, name: "n", provider: .codex, turn: .running, outcome: outcome, isCaller: true, isAddedByCaller: true)
        return try [
            "SessionSpawnParams": keys(SessionSpawnParams(
                sessionID: id, prompt: "p", base: "b", projectRoot: true, provider: .codex, model: "m", effort: "low", completion: "c",
                projectID: project, asAgent: true)),
            "SpawnPlanDraftItem": keys(SpawnPlanDraftItem(
                title: "t", purpose: "p", provider: .codex, model: "m", projectRoot: true, projectID: project, asAgent: true)),
            "SessionDigest": keys(SessionDigest(
                id: id, name: "n", projectID: project, projectName: "P", status: .idle, outcome: outcome, isChild: true, git: GitSummary(branch: "b"),
                model: "m", effort: "low", agents: [digest])),
            "AgentDigest": keys(digest),
            "SessionCreated": keys(SessionCreated(session: session, promptError: ProtocolError(code: .notFound, message: "m"), agentID: agent)),
            "SpawnWorkspaceKind": [SpawnWorkspaceKind.root, .session, .worktree].map(\.rawValue),
        ]
    }
}
