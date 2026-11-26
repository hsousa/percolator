import Foundation
import PercolatorProtocol
import os

/// Rebuilding a conversation from the agent's history (read by its provider) and its `TurnLog`: pure, so it runs off the actor.
extension AgentSupervisor {
    /// A conversation rebuilt from the agent's history, with the context its last top-level reply held.
    struct RebuiltConversation {
        var conversation: Conversation
        var contextUsage: Int?
        /// History before `conversation` the provider left out of a recent-first read (#648).
        var older: ConversationHub.Older?
    }

    /// Reads the newest `recentBytes` or so of the history through the agent's provider (`rebuildRecentHistory`); turn
    /// results it doesn't carry come from the agent's `TurnLog`. No provider (an unregistered one), no conversation id or
    /// no history is an empty conversation.
    @concurrent
    static func rebuildConversation(
        agent: AgentID, conversationID: String?, provider: (any AgentProvider)?, history: HistoryContext, turnLog: TurnLog?,
        attachments: AttachmentResolver?, recentBytes: Int
    ) async -> RebuiltConversation {
        let signpost = Perf.daemon.beginInterval(Perf.Name.historyRebuild, id: Perf.daemon.makeSignpostID(), "recent")
        defer { Perf.daemon.endInterval(Perf.Name.historyRebuild, signpost) }
        guard let id = conversationID, let provider,
              var rebuilt = await provider.rebuildRecentHistory(
                  conversationID: id, context: history, byteBudget: provider.historyByteBudget, recentBytes: recentBytes
              ) else {
            return RebuiltConversation(conversation: Conversation())
        }
        if let attachments { rebuilt = attachments.resolve(rebuilt) }
        // This check is the one that counts: `rebuild` merges the log's results only into a history that has none of its own.
        var result = rebuild(
            rebuilt, turns: rebuilt.hasTurnResults ? [] : turnLog?.read(agent) ?? [],
            idleCompactions: turnLog?.readIdleCompactions(agent).map(\.compaction) ?? []
        )
        // The merge left out results older than every timed record: those belong to the older part.
        result.older = rebuilt.older.map { ConversationHub.Older(history: $0, turnsBefore: rebuilt.records.compactMap(\.timestamp).min()) }
        return result
    }

    /// The part of the history `older` names, rebuilt on its own: the turn results recorded before `older.turnsBefore`
    /// (none without it), the idle compactions whose notices it holds. Empty when the provider can't read it any more.
    @concurrent
    static func rebuildOlderConversation(
        agent: AgentID, conversationID: String, provider: any AgentProvider, older: ConversationHub.Older, history: HistoryContext,
        turnLog: TurnLog?, attachments: AttachmentResolver?
    ) async -> Conversation {
        let signpost = Perf.daemon.beginInterval(Perf.Name.historyRebuild, id: Perf.daemon.makeSignpostID(), "older")
        defer { Perf.daemon.endInterval(Perf.Name.historyRebuild, signpost) }
        guard var rebuilt = await provider.rebuildOlderHistory(conversationID: conversationID, context: history, older: older.history) else {
            return Conversation()
        }
        if let attachments { rebuilt = attachments.resolve(rebuilt) }
        var turns: [TurnLog.Entry] = []
        if !rebuilt.hasTurnResults, let before = older.turnsBefore {
            turns = (turnLog?.read(agent) ?? []).filter { $0.at < before }
        }
        return rebuild(rebuilt, turns: turns, idleCompactions: turnLog?.readIdleCompactions(agent).map(\.compaction) ?? []).conversation
    }

    static func rebuildConversation(_ history: RebuiltHistory, turns: [TurnLog.Entry]) -> Conversation {
        rebuild(history, turns: turns).conversation
    }

    /// Folds the history's records and, unless they carry their own (`hasTurnResults`), puts each recorded turn result
    /// (`turns`, oldest first) right after the last item whose record is no newer than it. A record without a timestamp
    /// counts as the previous record's time; results older than every timed record (a tail-cut transcript, or a
    /// conversation before `/clear`) are left out, and results at the same position keep their order. Then shows the
    /// `idleCompactions` (`showIdleCompactions`).
    static func rebuild(_ history: RebuiltHistory, turns: [TurnLog.Entry], idleCompactions: [TurnLog.IdleCompaction] = []) -> RebuiltConversation {
        var rebuilt = mergeTurns(history, turns: turns)
        showIdleCompactions(idleCompactions, in: &rebuilt.conversation)
        return rebuilt
    }

    /// Each idle compaction (#449) shows as it did live: its notice (text and level; the history's time stays) in place of
    /// the history's notice with the same id, and the prompt row right after that notice, when it is the compaction's
    /// prompt, left out. A compaction whose notice isn't in the history (cut off, an id-less notice) changes nothing.
    static func showIdleCompactions(_ compactions: [TurnLog.IdleCompaction], in conversation: inout Conversation) {
        for compaction in compactions {
            guard let id = compaction.notice.id, let index = conversation.items.firstIndex(where: {
                if case let .notice(notice) = $0 { notice.id == id } else { false }
            }), case var .notice(notice) = conversation.items[index] else { continue }
            notice.text = compaction.notice.text
            notice.level = compaction.notice.level
            conversation.items[index] = .notice(notice)
            let next = index + 1
            if next < conversation.items.count, case let .user(message) = conversation.items[next], message.text == compaction.prompt {
                conversation.items.remove(at: next)
            }
        }
    }

    private static func mergeTurns(_ history: RebuiltHistory, turns: [TurnLog.Entry]) -> RebuiltConversation {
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
