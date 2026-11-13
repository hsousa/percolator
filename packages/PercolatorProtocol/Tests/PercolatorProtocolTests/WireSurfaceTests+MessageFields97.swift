import Foundation
@testable import PercolatorProtocol

/// Version 97's message field pins (#586): 96's plus `Conversation.toolActivity` and `ToolActivity` (first pinned here).
extension WireSurfaceTests {
    static let messageFieldSurfaces97: [String: [String]] = messageFieldSurfaces96.merging([
        "Conversation": ["items", "pendingRequests", "queue", "tasks", "toolActivity", "toolResults"],
        "ToolActivity": ["checkingPermission", "elapsedSeconds", "toolUseID"],
    ]) { _, added in added }

    /// The keys of 97's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields97() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let activity = ToolActivity(toolUseID: "t", elapsedSeconds: 30, checkingPermission: true)
        return try [
            "Conversation": keys(Conversation(
                queue: PromptQueue(items: [QueuedPrompt(id: "q", text: "t", queuedAt: Date(timeIntervalSince1970: 0))]),
                toolActivity: ["t": activity]
            )),
            "ToolActivity": keys(activity),
        ]
    }
}
