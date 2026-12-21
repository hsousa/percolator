import Foundation
@testable import PercolatorProtocol

/// Version 216's message field pins (#1512): 215's plus `AgentPromptParams.delivery`, `QueuedPromptTarget.deliver`,
/// `QueuedPrompt.delivered|quickReply`, `UserMessage.midTurn|quickReply` and `QuickReply`.
extension WireSurfaceTests {
    static let messageFieldSurfaces216: [String: [String]] = messageFieldSurfaces215.merging([
        "AgentPromptParams": ["agentID", "attachments", "declining", "delivery", "text"],
        "QueuedPromptTarget": ["agentID", "deliver", "id"],
        "QueuedPrompt": ["attachments", "delivered", "id", "next", "origin", "queuedAt", "quickReply", "text"],
        "UserMessage": ["attachments", "id", "midTurn", "parentToolUseID", "quickReply", "sentAt", "text"],
        "QuickReply": ["messageID", "text"],
    ]) { _, added in added }

    /// The keys of 216's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields216() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
        let date = Date(timeIntervalSince1970: 0)
        let attachments = [PromptAttachment(number: 1, id: AttachmentID(hashing: Data([1])))]
        return try [
            "AgentPromptParams": keys(AgentPromptParams(agentID: agent, text: "t", attachments: attachments, declining: "r", delivery: .now)),
            "QueuedPromptTarget": keys(QueuedPromptTarget(agentID: agent, id: "q", deliver: true)),
            "QueuedPrompt": keys(QueuedPrompt(
                id: "q", text: "t", queuedAt: date, attachments: attachments, origin: .agentCompaction, next: "n", delivered: true, quickReply: "r")),
            "UserMessage": keys(UserMessage(
                id: "u", text: "t", parentToolUseID: "p", sentAt: date, attachments: attachments, midTurn: true, quickReply: "r")),
            "QuickReply": keys(QuickReply(messageID: "u", text: "r")),
        ]
    }
}
