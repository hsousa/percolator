import Foundation
@testable import PercolatorProtocol

/// Version 187's message field pins (#1333): 186's plus `AgentCompactParams.next`, `QueuedPrompt.origin|next`.
extension WireSurfaceTests {
    static let messageFieldSurfaces187: [String: [String]] = messageFieldSurfaces186.merging([
        "AgentCompactParams": ["agentID", "focus", "minTokens", "next"],
        "QueuedPrompt": ["attachments", "id", "next", "origin", "queuedAt", "text"],
    ]) { _, added in added }

    /// The keys of 187's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields187() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
        let attachment = PromptAttachment(number: 1, id: AttachmentID(hashing: Data([1])))
        return try [
            "AgentCompactParams": keys(AgentCompactParams(agentID: agent, focus: "f", minTokens: 1, next: "n")),
            "QueuedPrompt": keys(QueuedPrompt(
                id: "q", text: "t", queuedAt: Date(timeIntervalSince1970: 0), attachments: [attachment], origin: .agentCompaction, next: "n")),
        ]
    }
}
