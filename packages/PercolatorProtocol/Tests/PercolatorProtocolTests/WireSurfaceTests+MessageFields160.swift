import Foundation
@testable import PercolatorProtocol

/// Version 160's message field pins (#1132, ADR 0034): 159's plus `projectID` on `SessionSpawnParams`, `SpawnPlanItem` and
/// `SpawnPlanDraftItem`, and `SessionDigests.projects` (`ProjectDigest`).
extension WireSurfaceTests {
    static let messageFieldSurfaces160: [String: [String]] = messageFieldSurfaces159.merging([
        "SessionSpawnParams": ["base", "completion", "effort", "model", "projectID", "projectRoot", "prompt", "provider", "sessionID"],
        "SpawnPlanItem": ["childID", "id", "model", "projectID", "promptExcerpt", "provider", "purpose", "title", "workspace"],
        "SpawnPlanDraftItem": ["model", "projectID", "projectRoot", "provider", "purpose", "title"],
        "SessionDigests": ["projects", "sessions"],
        "ProjectDigest": ["id", "name"],
    ]) { _, added in added }

    /// The keys of 160's pinned types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields160() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let host = HostID(rawValue: "h")
        let session = SessionID(host: host, local: "s")
        let project = ProjectID(host: host, local: "p")
        let spawn = SessionSpawnParams(
            sessionID: session, prompt: "p", base: "b", projectRoot: true, provider: .codex, model: "m", effort: "e", completion: "c", projectID: project
        )
        let item = SpawnPlanItem(
            id: "i", title: "t", purpose: "p", provider: .codex, model: "m", workspace: .root, projectID: project, childID: session, promptExcerpt: "x",
            agentID: AgentID(host: host, local: "a")
        )
        let draft = SpawnPlanDraftItem(title: "t", purpose: "p", provider: .codex, model: "m", projectRoot: true, projectID: project)
        let digest = ProjectDigest(id: project, name: "n")
        return [
            "SessionSpawnParams": try keys(spawn),
            "SpawnPlanItem": try keys(item),
            "SpawnPlanDraftItem": try keys(draft),
            "SessionDigests": try keys(SessionDigests(sessions: [], projects: [digest])),
            "ProjectDigest": try keys(digest),
        ]
    }
}
