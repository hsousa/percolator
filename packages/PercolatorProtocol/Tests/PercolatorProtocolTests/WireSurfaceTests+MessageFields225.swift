import Foundation
@testable import PercolatorProtocol

/// Version 225's message field pins (#1454): 224's plus the params of `session.markSeen` and of adding, closing and
/// naming agents, and the agent a notification, a message or a spawn plan is for.
extension WireSurfaceTests {
    static let messageFieldSurfaces225: [String: [String]] = messageFieldSurfaces224.merging([
        "SessionSeenParams": ["agentID", "sessionID"],
        "AgentCreateParams": ["accountID", "agentID", "attachments", "prompt", "provider", "sessionID", "settings"],
        "AgentCloseParams": ["agentID", "force"],
        "AgentRenameParams": ["agentID", "name"],
        "HostNotification": ["agentID", "approval", "body", "id", "kind", "limitKind", "resetsAt", "sessionID", "terminalID", "title"],
        "SessionSendParams": ["sessionID", "text", "to", "toAgent"],
        "SpawnPlan": ["agentID", "approvedBy", "id", "items", "mode", "requestedAt", "state", "summary"],
        "SpawnPlanItem": ["agentID", "childID", "id", "model", "projectID", "promptExcerpt", "provider", "purpose", "title", "workspace"],
    ]) { $1 }

    /// The keys of 225's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields225() throws -> [String: [String]] {
        let host = HostID(rawValue: "h")
        let (session, agent) = (SessionID(host: host, local: "s"), AgentID(host: host, local: "a"))
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try [
            "SessionSeenParams": keys(SessionSeenParams(sessionID: session, agentID: agent)),
            "AgentCreateParams": keys(AgentCreateParams(
                sessionID: session, agentID: agent, prompt: "p", attachments: [], provider: .codex, accountID: "acc", settings: AgentSettings(model: "m"))),
            "AgentCloseParams": keys(AgentCloseParams(agentID: agent, force: true)),
            "AgentRenameParams": keys(AgentRenameParams(agentID: agent, name: "n")),
            "SessionSendParams": keys(SessionSendParams(sessionID: session, to: session, text: "t", toAgent: agent)),
        ]
    }
}
