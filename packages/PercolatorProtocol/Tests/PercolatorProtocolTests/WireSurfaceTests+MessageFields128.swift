import Foundation
@testable import PercolatorProtocol

/// Version 128's message field pins (#910): 120's plus `Conversation.compaction` and `CompactionActivity`.
extension WireSurfaceTests {
    static let messageFieldSurfaces128: [String: [String]] = messageFieldSurfaces120.merging([
        "Conversation": ["compaction", "items", "pendingRequests", "queue", "tasks", "toolActivity", "toolResults"],
        "CompactionActivity": ["active", "startedAt"],
    ]) { _, added in added }

    /// The keys of 128's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields128() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let compaction = CompactionActivity(active: true, startedAt: Date(timeIntervalSince1970: 0))
        return try [
            "Conversation": keys(Conversation(
                queue: PromptQueue(items: [QueuedPrompt(id: "q", text: "t", queuedAt: Date(timeIntervalSince1970: 0))]),
                toolActivity: ["t": ToolActivity(toolUseID: "t", elapsedSeconds: 30, checkingPermission: true)],
                compaction: compaction
            )),
            "CompactionActivity": keys(compaction),
        ]
    }
}
