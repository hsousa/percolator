import Foundation
import PercolatorProtocol

/// Cuts a conversation into wire-sized pieces: the newest items for a subscribe snapshot, older pages for
/// `agent.history`. Items are measured by their encoded JSON plus their tool results, newest first; a piece never splits
/// an item and always holds at least one, so paging always makes progress (an item bigger than a frame still fails at
/// send time, where `DaemonServer.send` swaps in an error as a last resort).
enum ConversationWindow {
    /// Bytes of items (and their tool results) in one snapshot or page: well under `FrameCodec.maxFrameLength`.
    static let byteBudget = 4 * 1024 * 1024
    /// Bytes of tasks in a snapshot, on top of `byteBudget`: 200 maximal tasks could otherwise fill a frame by themselves.
    static let taskByteBudget = 1024 * 1024
    static let defaultPageLimit = 200
    static let maxPageLimit = 1000

    /// The newest items of `conversation` within `budget`, with their tool results, the session info, the pending
    /// requests and the running tools' activity. `hasMore` says older items were left out.
    static func latest(
        of conversation: Conversation, budget: Int = byteBudget, taskBudget: Int = taskByteBudget
    ) -> (conversation: Conversation, hasMore: Bool) {
        let cut = cut(conversation, end: conversation.items.count, limit: .max, budget: budget)
        let window = Conversation(
            info: conversation.info,
            items: Array(conversation.items[cut.start...]),
            toolResults: cut.toolResults,
            pendingRequests: conversation.pendingRequests,
            tasks: newestTasks(conversation.tasks, budget: taskBudget),
            queue: conversation.queue,
            toolActivity: conversation.toolActivity,
            baseIndex: conversation.baseIndex + cut.start
        )
        return (window, cut.start > 0)
    }

    /// The newest tasks (the list is oldest first) that fit `budget`, in order; the newest is always kept.
    private static func newestTasks(_ tasks: [AgentTask], budget: Int) -> [AgentTask] {
        let encoder = PercolatorJSON.encoder()
        var used = 0
        var start = tasks.count
        while start > 0 {
            let size = encodedSize(tasks[start - 1], encoder)
            if start < tasks.count, used + size > budget { break }
            used += size
            start -= 1
        }
        return Array(tasks[start...])
    }

    /// Up to `limit` items (default `defaultPageLimit`, at most `maxPageLimit`) and `budget` bytes, ending just before
    /// absolute index `before` (clamped to the conversation).
    static func page(of conversation: Conversation, agent: AgentID, before: Int, limit: Int?, budget: Int = byteBudget) -> AgentHistoryPage {
        let count = min(max(limit ?? defaultPageLimit, 1), maxPageLimit)
        // Clamped into the conversation before subtracting, so a hostile `before` (e.g. `Int.min`) can't overflow.
        let end = min(max(before, conversation.baseIndex), conversation.baseIndex + conversation.items.count) - conversation.baseIndex
        let cut = cut(conversation, end: end, limit: count, budget: budget)
        return AgentHistoryPage(
            agentID: agent,
            firstIndex: conversation.baseIndex + cut.start,
            items: Array(conversation.items[cut.start ..< end]),
            toolResults: cut.toolResults,
            hasMore: cut.start > 0
        )
    }

    /// The tool calls an item makes (their results travel with it).
    static func toolUseIDs(in item: ConversationItem) -> [String] {
        guard case let .assistant(message) = item else { return [] }
        return message.blocks.compactMap { if case let .toolUse(use) = $0 { use.id } else { nil } }
    }

    /// Walks back from `end` (exclusive, relative to `items`) while the items fit.
    private static func cut(_ conversation: Conversation, end: Int, limit: Int, budget: Int) -> (start: Int, toolResults: [String: ToolResult]) {
        let encoder = PercolatorJSON.encoder()
        var start = end
        var used = 0
        var results: [String: ToolResult] = [:]
        while start > 0, end - start < limit {
            let item = conversation.items[start - 1]
            var itemResults: [String: ToolResult] = [:]
            for id in toolUseIDs(in: item) {
                if let result = conversation.toolResults[id] { itemResults[id] = result }
            }
            let size = encodedSize(item, encoder) + itemResults.values.reduce(0) { $0 + encodedSize($1, encoder) }
            if start < end, used + size > budget { break }
            used += size
            results.merge(itemResults) { current, _ in current }
            start -= 1
        }
        return (start, results)
    }

    private static func encodedSize<Value: Encodable>(_ value: Value, _ encoder: JSONEncoder) -> Int {
        (try? encoder.encode(value).count) ?? 0
    }
}
