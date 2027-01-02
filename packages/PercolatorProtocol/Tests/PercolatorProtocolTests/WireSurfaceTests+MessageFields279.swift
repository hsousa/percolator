import Foundation
@testable import PercolatorProtocol

/// Version 279's message field pins (#1732): 278's plus agents asking for projects.
extension WireSurfaceTests {
    static let messageFieldSurfaces279: [String: [String]] = messageFieldSurfaces278.merging([
        "ProjectRequest": [
            "agentID", "cloneID", "failure", "id", "kind", "name", "parent", "path", "projectID", "reason", "requestedAt", "risk", "space", "state", "url",
        ],
        "ProjectRequestParams": ["kind", "name", "parent", "path", "reason", "sessionID", "space", "url"],
        "ProjectRequestAnswerParams": ["answer", "git", "name", "parent", "path", "requestID", "sessionID", "space"],
        "ProjectRequested": ["project", "requestID"],
        "ProjectRequested.Added": ["id", "name", "path", "space"],
    ]) { $1 }

    /// 245's plus the session's project requests.
    static let promptFirstFields279: [String: [String]] = promptFirstFields245.merging([
        "Session": ((promptFirstFields245["Session"] ?? []) + ["projectRequests"]).sorted(),
    ]) { $1 }

    /// The keys of 279's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields279() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let host = browserTab.host
        let (session, space) = (SessionID(host: host, local: "s"), SpaceID(host: host, local: "s"))
        let added = ProjectRequested.Added(id: ProjectID(host: host, local: "p"), name: "n", path: "/p", space: "Work")
        return [
            "ProjectRequest": try keys(ProjectRequest(
                id: "r", kind: .folder, path: "/p", url: "u", name: "n", space: space, parent: "/", reason: "r", risk: .home,
                requestedAt: Date(timeIntervalSince1970: 0), agentID: AgentID(host: host, local: "a"), state: .working, cloneID: "c",
                failure: ProjectCloneFailure(kind: .other), projectID: ProjectID(host: host, local: "p"))),
            "ProjectRequestParams": try keys(ProjectRequestParams(
                sessionID: session, kind: .clone, path: "/p", url: "u", name: "n", space: "s", parent: "/", reason: "r")),
            "ProjectRequestAnswerParams": try keys(ProjectRequestAnswerParams(
                sessionID: session, requestID: "r", answer: .allow, path: "/p", name: "n", space: space, parent: "/", git: true)),
            "ProjectRequested": try keys(ProjectRequested(requestID: "r", project: added)),
            "ProjectRequested.Added": try keys(added),
        ]
    }
}
