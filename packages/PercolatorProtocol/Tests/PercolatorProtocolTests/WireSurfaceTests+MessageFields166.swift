import Foundation
@testable import PercolatorProtocol

/// Version 166's message field pins (#1154): 165's plus diff scopes and commits.
extension WireSurfaceTests {
    static let messageFieldSurfaces166: [String: [String]] = messageFieldSurfaces165.merging([
        "DiffSubscribeParams": ["scope", "sessionID"],
        "DiffCommitParams": ["sessionID", "sha"],
        "DiffCommit": ["sha", "subject"],
        "DiffSummary": ["base", "commit", "commits", "commitsTruncated", "files", "revision", "scope", "sessionID", "truncated"],
        "DiffFileParams": ["commit", "path", "scope", "sessionID"],
        "DiffBlobParams": ["commit", "path", "scope", "sessionID", "side", "sizeOnly"],
    ]) { _, added in added }

    /// The keys of 166's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields166() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let session = SessionID(host: HostID(rawValue: "local"), local: "s")
        let sha = String(repeating: "a", count: 40)
        let commit = DiffCommit(sha: sha, subject: "s")
        return try [
            "DiffSubscribeParams": keys(DiffSubscribeParams(sessionID: session, scope: .uncommitted)),
            "DiffCommitParams": keys(DiffCommitParams(sessionID: session, sha: sha)),
            "DiffCommit": keys(commit),
            "DiffSummary": keys(DiffSummary(
                sessionID: session, revision: 1, base: "b", files: [], truncated: true, scope: .session, commit: sha, commits: [commit],
                commitsTruncated: true
            )),
            "DiffFileParams": keys(DiffFileParams(sessionID: session, path: "a", scope: .session, commit: sha)),
            "DiffBlobParams": keys(DiffBlobParams(sessionID: session, path: "a", side: .base, sizeOnly: true, scope: .session, commit: sha)),
        ]
    }
}
