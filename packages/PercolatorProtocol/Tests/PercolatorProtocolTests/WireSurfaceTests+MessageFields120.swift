import Foundation
@testable import PercolatorProtocol

/// Version 120's message field pins (#907): 119's plus `AttachmentBeginParams.projectID` and the pending-move/discard params.
extension WireSurfaceTests {
    static let messageFieldSurfaces120: [String: [String]] = messageFieldSurfaces119.merging([
        "AttachmentBeginParams": ["agentID", "mimeType", "name", "projectID", "size"],
        "AttachmentMovePendingParams": ["agentID", "fromProjectID", "toProjectID"],
        "AttachmentDiscardPendingParams": ["agentID", "projectID"],
    ]) { _, added in added }

    /// The keys of 120's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields120() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try [
            "AttachmentBeginParams": keys(AttachmentBeginParams(agentID: agent, name: "a", mimeType: "text/plain", size: 0, projectID: project.id)),
            "AttachmentMovePendingParams": keys(AttachmentMovePendingParams(agentID: agent, fromProjectID: project.id, toProjectID: project.id)),
            "AttachmentDiscardPendingParams": keys(AttachmentDiscardPendingParams(projectID: project.id, agentID: agent)),
        ]
    }
}
