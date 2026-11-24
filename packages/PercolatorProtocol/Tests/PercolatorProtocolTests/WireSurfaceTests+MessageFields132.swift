import Foundation
@testable import PercolatorProtocol

/// Version 132's message field pins (#938): 131's plus `SessionSpawnParams.model|effort` and `SessionDigest.model|effort`.
extension WireSurfaceTests {
    static let messageFieldSurfaces132: [String: [String]] = messageFieldSurfaces131.merging([
        "SessionSpawnParams": ["base", "effort", "model", "projectRoot", "prompt", "provider", "sessionID"],
        "SessionDigest": ["effort", "git", "id", "isChild", "model", "name", "outcome", "projectID", "projectName", "status"],
    ]) { _, added in added }

    /// The keys of 132's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields132() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let session = SessionID(host: HostID(rawValue: "h"), local: "s")
        let spawn = SessionSpawnParams(
            sessionID: session, prompt: "p", base: "b", projectRoot: true, provider: ProviderID(rawValue: "claude"), model: "m", effort: "low"
        )
        let digest = SessionDigest(
            id: session, name: "n", projectID: ProjectID(host: HostID(rawValue: "h"), local: "p"), projectName: "p", status: .idle,
            outcome: SessionOutcome(state: .done, summary: "s", at: Date(timeIntervalSince1970: 0)), isChild: true,
            git: GitSummary(branch: "b"), model: "m", effort: "low"
        )
        return try ["SessionSpawnParams": keys(spawn), "SessionDigest": keys(digest)]
    }
}
