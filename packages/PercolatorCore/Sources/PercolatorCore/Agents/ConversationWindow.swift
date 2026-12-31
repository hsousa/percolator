import Foundation
import PercolatorProtocol
import Synchronization

/// Cuts a conversation into wire-sized pieces: the newest items for a subscribe snapshot, older pages for
/// `agent.history`. Items are measured by their encoded JSON plus their tool results, newest first; a piece never splits
/// an item and always holds at least one, so paging always makes progress (an item bigger than a frame still fails at
/// send time, where `DaemonServer.send` swaps in an error as a last resort).
enum ConversationWindow {
    /// Bytes of items (and their tool results) in one history page: well under `FrameCodec.maxFrameLength`.
    static let byteBudget = 4 * 1024 * 1024
    /// Bytes of items in a subscribe snapshot (#648): the first view needs only the newest turns, and opening a session
    /// encodes, sends and builds rows for all of them. Older items come by pages of `byteBudget`.
    static let snapshotByteBudget = 1024 * 1024
    /// Bytes of tasks in a snapshot, on top of the items' budget: 200 maximal tasks could otherwise fill a frame by themselves.
    static let taskByteBudget = 1024 * 1024
    static let defaultPageLimit = 200
    static let maxPageLimit = 1000

    /// What a cut knows besides the conversation: the channel's measured item sizes, and whether older history exists
    /// that isn't in the conversation yet (`ConversationHub.Older`).
    struct Context: Sendable {
        var sizes: ItemSizes?
        var hasOlder = false
        /// The peer takes markers for larger tool results and asks for what it shows (`ToolResult.leftOut`, #1704).
        var leavesOutResults = false
    }

    /// The newest items of `conversation` within `budget`, with their tool results, the session info, the pending
    /// requests and the running tools' activity. `hasMore` says older items were left out or aren't loaded yet.
    static func latest(
        of conversation: Conversation, budget: Int = snapshotByteBudget, taskBudget: Int = taskByteBudget, context: Context = Context()
    ) -> (conversation: Conversation, hasMore: Bool) {
        let cut = cut(conversation, end: conversation.items.count, limit: .max, budget: budget, context: context, fillsWithResults: true)
        let window = Conversation(
            info: conversation.info,
            items: Array(conversation.items[cut.start...]),
            toolResults: cut.toolResults,
            pendingRequests: conversation.pendingRequests,
            tasks: newestTasks(conversation.tasks, budget: taskBudget),
            queue: conversation.queue,
            toolActivity: conversation.toolActivity,
            compaction: conversation.compaction,
            baseIndex: conversation.baseIndex + cut.start
        )
        return (window, cut.start > 0 || context.hasOlder)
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
    static func page(
        of conversation: Conversation, agent: AgentID, before: Int, limit: Int?, budget: Int = byteBudget, context: Context = Context()
    ) -> AgentHistoryPage {
        let count = min(max(limit ?? defaultPageLimit, 1), maxPageLimit)
        // Clamped into the conversation before subtracting, so a hostile `before` (e.g. `Int.min`) can't overflow.
        let end = min(max(before, conversation.baseIndex), conversation.baseIndex + conversation.items.count) - conversation.baseIndex
        let cut = cut(conversation, end: end, limit: count, budget: budget, context: context, fillsWithResults: false)
        return AgentHistoryPage(
            agentID: agent,
            firstIndex: conversation.baseIndex + cut.start,
            items: Array(conversation.items[cut.start ..< end]),
            toolResults: cut.toolResults,
            hasMore: cut.start > 0 || context.hasOlder
        )
    }

    /// What a conversation says of the turn that a window from absolute index `start` begins inside (#1610).
    enum CutTurnScan: Equatable {
        /// The window starts on a prompt, holds nothing, or no prompt is before it.
        case none
        case found(CutTurn)
        /// No prompt between the conversation's own start and the window: rows below it may hold it. The newest turn
        /// result passed on the way, by absolute index.
        case below(resultIndex: Int?)
    }

    /// Walks back from the window to the prompt of the turn it starts inside (an interrupt marker shows no prompt: skipped).
    static func cutTurn(of conversation: Conversation, from start: Int, hasOlder: Bool) -> CutTurnScan {
        let offset = start - conversation.baseIndex
        guard conversation.items.indices.contains(offset) else { return .none }
        if case .user(let first) = conversation.items[offset], first.startsTurn, !first.isInterruptMarker { return .none }
        var resultIndex: Int?
        for index in conversation.items[..<offset].indices.reversed() {
            switch conversation.items[index] {
            case .user(let message) where message.startsTurn && !message.isInterruptMarker: return .found(CutTurn(prompt: message, resultIndex: resultIndex))
            case .turnResult: resultIndex = resultIndex ?? conversation.baseIndex + index
            default: break
            }
        }
        return hasOlder ? .below(resultIndex: resultIndex) : .none
    }

    /// The tool calls an item makes (their results travel with it).
    static func toolUseIDs(in item: ConversationItem) -> [String] {
        guard case let .assistant(message) = item else { return [] }
        return message.blocks.compactMap { if case let .toolUse(use) = $0 { use.id } else { nil } }
    }

    /// Walks back from `end` (exclusive, relative to `items`) while the items fit. For a peer that takes markers
    /// (`context.leavesOutResults`) larger results count and travel as those, every item staying in its place; with
    /// `fillsWithResults` the room left goes to the newest items' whole results, up to the first that doesn't fit.
    private static func cut(
        _ conversation: Conversation, end: Int, limit: Int, budget: Int, context: Context, fillsWithResults: Bool
    ) -> (start: Int, toolResults: [String: ToolResult]) {
        let encoder = PercolatorJSON.encoder()
        let sizes = context.sizes
        // Items whose results went as markers, newest first: offset, size with them, whole results.
        var marked: [(offset: Int, size: Int, results: [String: ToolResult])] = []
        var start = end
        var used = 0
        var results: [String: ToolResult] = [:]
        while start > 0, end - start < limit {
            let item = conversation.items[start - 1]
            var itemResults: [String: ToolResult] = [:]
            for id in toolUseIDs(in: item) {
                if let result = conversation.toolResults[id] { itemResults[id] = result }
            }
            let sent = context.leavesOutResults ? marking(itemResults, of: item) : itemResults
            let size = size(of: item, results: sent, at: conversation.baseIndex + start - 1)
            if start < end, used + size > budget { break }
            used += size
            results.merge(sent) { current, _ in current }
            start -= 1
            if sent.contains(where: { $0.value.leftOut == true }) { marked.append((start, size, itemResults)) }
        }
        guard fillsWithResults else { return (start, results) }
        for item in marked {
            let whole = size(of: conversation.items[item.offset], results: item.results, at: conversation.baseIndex + item.offset)
            guard used - item.size + whole <= budget else { break }
            used += whole - item.size
            results.merge(item.results) { _, whole in whole }
        }
        return (start, results)

        func size(of item: ConversationItem, results: [String: ToolResult], at index: Int) -> Int {
            sizes?.size(of: item, results: results, at: index) ?? measure(item, results: results, encoder)
        }
    }

    /// `results` of `item`'s calls with the larger ones as markers, but for a generated image's (shown while its turn is folded).
    private static func marking(_ results: [String: ToolResult], of item: ConversationItem) -> [String: ToolResult] {
        guard case let .assistant(message) = item else { return results }
        var marked = results
        for case let .toolUse(use) in message.blocks where !use.generatesImage {
            if let result = results[use.id], result.canBeLeftOut { marked[use.id] = result.markedLeftOut }
        }
        return marked
    }

    /// The whole results of `ids`, in order, within `budget` bytes (always at least one); `remaining`: the ids past it.
    static func toolResults(_ ids: [String], in results: [String: ToolResult], budget: Int = byteBudget) -> AgentToolResults {
        let encoder = PercolatorJSON.encoder()
        var answer = AgentToolResults(results: [])
        var used = 0
        for (offset, id) in ids.enumerated() {
            guard let result = results[id] else { continue }
            let size = encodedSize(result, encoder)
            if !answer.results.isEmpty, used + size > budget {
                answer.remaining = Array(ids[offset...])
                break
            }
            used += size
            answer.results.append(result)
        }
        return answer
    }

    /// An item's encoded size plus its tool results'.
    static func measure(_ item: ConversationItem, results: [String: ToolResult], _ encoder: JSONEncoder = PercolatorJSON.encoder()) -> Int {
        encodedSize(item, encoder) + results.values.reduce(0) { $0 + encodedSize($1, encoder) }
    }

    private static func encodedSize<Value: Encodable>(_ value: Value, _ encoder: JSONEncoder) -> Int {
        (try? encoder.encode(value).count) ?? 0
    }
}

/// One hub channel's measured item sizes (`ConversationWindow.measure`) by absolute index (#648): every snapshot and page
/// cut measures the items it walks, which used to encode them all again each time. A size is reused only while the item
/// and its tool results equal what was measured (an unchanged copy compares by storage identity). Holding the copy makes
/// the channel's next in-place change of that item (a streaming reply) copy it once. Lives and dies with its channel, so
/// an evicted, cleared or archived conversation starts empty.
final class ItemSizes: Sendable {
    typealias Measure = @Sendable (ConversationItem, [String: ToolResult]) -> Int

    private struct Entry {
        var item: ConversationItem
        var results: [String: ToolResult]
        var size: Int
    }

    /// One item's entries: with its whole results and, for peers that take them, with markers (#1704).
    private struct Entries {
        var whole: Entry?
        var marked: Entry?
    }

    private let entries = Mutex<[Int: Entries]>([:])
    private let measure: Measure

    init(measure: @escaping Measure = { ConversationWindow.measure($0, results: $1) }) {
        self.measure = measure
    }

    func size(of item: ConversationItem, results: [String: ToolResult], at index: Int) -> Int {
        let field: WritableKeyPath<Entries, Entry?> & Sendable = results.contains { $0.value.leftOut == true } ? \.marked : \.whole
        let known = entries.withLock { entries -> Int? in
            guard let entry = entries[index]?[keyPath: field], entry.item == item, entry.results == results else { return nil }
            return entry.size
        }
        if let known { return known }
        // Measured outside the lock: two cuts racing on a new item both measure it, and the later store wins.
        let size = measure(item, results)
        entries.withLock { $0[index, default: Entries()][keyPath: field] = Entry(item: item, results: results, size: size) }
        return size
    }
}
