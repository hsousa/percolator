import Foundation
import PercolatorProtocol

/// Rebuilding a conversation from the agent's history (read by its provider) and its `TurnLog`: pure, so it runs off the actor.
extension AgentSupervisor {
    /// A conversation rebuilt from the agent's history, with the context its last top-level reply held.
    struct RebuiltConversation {
        var conversation: Conversation
        var contextUsage: Int?
    }

    /// Reads the history through the agent's provider; turn results it doesn't carry come from the agent's `TurnLog`. No
    /// provider (an unregistered one), no conversation id or no history is an empty conversation.
    @concurrent
    static func rebuildConversation(
        agent: AgentID, conversationID: String?, provider: (any AgentProvider)?, history: HistoryContext, turnLog: TurnLog?,
        attachments: AttachmentResolver?
    ) async -> RebuiltConversation {
        guard let id = conversationID, let provider,
              var rebuilt = await provider.rebuildHistory(conversationID: id, context: history, byteBudget: provider.historyByteBudget) else {
            return RebuiltConversation(conversation: Conversation())
        }
        if let attachments { rebuilt = attachments.resolve(rebuilt) }
        // This check is the one that counts: `rebuild` merges the log's results only into a history that has none of its own.
        return rebuild(rebuilt, turns: rebuilt.hasTurnResults ? [] : turnLog?.read(agent) ?? [])
    }

    static func rebuildConversation(_ history: RebuiltHistory, turns: [TurnLog.Entry]) -> Conversation {
        rebuild(history, turns: turns).conversation
    }

    /// Folds the history's records and, unless they carry their own (`hasTurnResults`), puts each recorded turn result
    /// (`turns`, oldest first) right after the last item whose record is no newer than it. A record without a timestamp
    /// counts as the previous record's time; results older than every timed record (a tail-cut transcript, or a
    /// conversation before `/clear`) are left out, and results at the same position keep their order.
    static func rebuild(_ history: RebuiltHistory, turns: [TurnLog.Entry]) -> RebuiltConversation {
        var conversation = Conversation()
        // Per timed record: the item count after it, and the earliest timestamp from it to the end (non-decreasing, so a
        // binary search finds the last record no newer than a result even if the CLI's timestamps aren't monotonic).
        var counts: [Int] = []
        var stamps: [Date] = []
        var previous: Date?
        let timed = !turns.isEmpty && !history.hasTurnResults
        for record in history.records {
            for event in record.events {
                conversation.apply(event)
            }
            guard timed else { continue }
            guard let stamp = record.timestamp ?? previous else { continue }
            previous = stamp
            counts.append(conversation.items.count)
            stamps.append(stamp)
        }
        // A transcript has no `system/init`, so the composer's model/mode/effort may come from what the history shows.
        if conversation.info == nil { conversation.info = history.info }
        let contextUsage = history.contextUsage
        guard !stamps.isEmpty else { return RebuiltConversation(conversation: conversation, contextUsage: contextUsage) }
        // Assumes the CLI never appends a line with an older timestamp after a later prompt: lines copied in on resume or
        // compaction would pull a result forward to before them. The rule follows the plan.
        var earliest = stamps
        for index in earliest.indices.dropLast().reversed() {
            earliest[index] = min(earliest[index], earliest[index + 1])
        }
        var insertions: [(position: Int, result: TurnResult)] = []
        for entry in turns {
            // The number of lines whose suffix minimum is <= the result's time; the last of them is the line it follows.
            var low = 0, high = earliest.count
            while low < high {
                let middle = (low + high) / 2
                if earliest[middle] <= entry.at { low = middle + 1 } else { high = middle }
            }
            guard low > 0 else { continue }
            insertions.append((counts[low - 1], entry.result))
        }
        // Back to front so earlier positions stay valid; at one position, the later result goes in first.
        for insertion in insertions.enumerated().sorted(by: { ($0.element.position, $0.offset) > ($1.element.position, $1.offset) }) {
            conversation.items.insert(.turnResult(insertion.element.result), at: insertion.element.position)
        }
        return RebuiltConversation(conversation: conversation, contextUsage: contextUsage)
    }
}
