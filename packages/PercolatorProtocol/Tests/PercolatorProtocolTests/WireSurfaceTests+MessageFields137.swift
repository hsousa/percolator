import Foundation
@testable import PercolatorProtocol

/// Version 137's message field pins (#930): 136's plus `AgentPromptParams.declining`.
extension WireSurfaceTests {
    static let messageFieldSurfaces137: [String: [String]] = messageFieldSurfaces136.merging([
        "AgentPromptParams": ["agentID", "attachments", "declining", "text"],
    ]) { _, added in added }

    /// The keys of 137's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields137() throws -> [String: [String]] {
        let params = AgentPromptParams(
            agentID: AgentID(host: HostID(rawValue: "h"), local: "a"), text: "t",
            attachments: [PromptAttachment(number: 1, id: AttachmentID(hashing: Data([1])))], declining: "r")
        let keys = (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(params)) as? [String: Any])?.keys.sorted() ?? []
        return ["AgentPromptParams": keys]
    }
}
