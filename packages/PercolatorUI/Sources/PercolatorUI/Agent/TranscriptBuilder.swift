import Foundation
import PercolatorClient
import PercolatorProtocol

public enum TranscriptBuilder {
    /// Queued prompts (`Conversation.queue`) follow the built rows in queue order, before the daemon's exit row.
    /// `activity` comes from the daemon: only a running turn streams, and an abnormal end the transcript doesn't show
    /// (launch failure, daemon restart) gets an exit row with Retry.
    /// Item rows are keyed by absolute index (`Conversation.baseIndex` + offset), so prepending an older page keeps every row's id.
    /// An idle agent's usage limit still in force at `now` takes the latest turn's error result's footer away (the
    /// limit banner speaks for it, #1079; the daemon clears the limit when the next turn starts), never an older one's.
    /// A turn's last reply repeating the error it ended on (`hidesErrorReply`) gets no row.
    /// `markingForkPoints` marks each finished turn's last reply (`markingForkPoints(_:isTurnActive:)`); the agent surface
    /// passes true.
    /// `showingActivity` ends a working turn's rows with the live `.activity` row (#579), before the queued prompts;
    /// the agent surface passes true.
    /// With both, the run the working turn ends in is the live slot (`liveRow`) and takes the activity row's place.
    /// `groupingToolCalls` turns each run of the agent's work (2+ steps, one a call) into one `.toolGroup` row (#580,
    /// #1291, `grouping(_:)`), at every level; the agent surface and Tasks detail pass true (both apps).
    public static func rows(
        from conversation: Conversation, activity: AgentActivity = AgentActivity(), now: Date = .now,
        markingForkPoints: Bool = false, showingActivity: Bool = false, groupingToolCalls: Bool = false,
        sending: UserMessage? = nil
    ) -> [TranscriptRow] {
        let signpost = Perf.transcript.beginInterval(Perf.Name.transcriptRows, id: Perf.transcript.makeSignpostID())
        defer { Perf.transcript.endInterval(Perf.Name.transcriptRows, signpost) }
        let items = conversation.items
        let toolIDs = Set(items.flatMap(toolIDs(in:)))
        var children: [String: [Int]] = [:]
        var top: [Int] = []
        for (offset, item) in items.enumerated() {
            if let parent = parentToolUseID(of: item), toolIDs.contains(parent) {
                children[parent, default: []].append(offset)
            } else {
                top.append(offset)
            }
        }
        var denials: [String: AgentNotice] = [:]
        for case .notice(let notice) in items {
            if let id = notice.toolUseID, toolIDs.contains(id) { denials[id] = notice }
        }
        let context = Context(
            items: items, results: conversation.toolResults, activity: conversation.toolActivity, children: children,
            streamingOffset: streamingOffset(in: conversation, activity: activity), base: conversation.baseIndex,
            limitTurn: limitTurn(top: top.reversed(), items: items, activity: activity, now: now), denials: denials,
            groupsToolCalls: groupingToolCalls,
            endedTurnsOffset: endedTurnsOffset(top: top.reversed(), items: items, activity: activity)
        )
        var visited = Set<String>()
        var rows = build(top, context, visited: &visited)
        if groupingToolCalls { rows = grouping(rows) }
        if markingForkPoints { rows = Self.markingForkPoints(rows, isTurnActive: activity.isTurnActive) }
        if showingActivity, groupingToolCalls, let live = liveRow(rows.last, of: conversation, activity: activity) {
            rows[rows.count - 1] = live
        }
        rows.append(contentsOf: tail(
            of: conversation, activity: activity, after: rows, showingActivity: showingActivity, sending: sending))
        return rows
    }

    /// `last`, the conversation's last row, as the turn's live slot (#1316): a run of calls, a lone one, or a thought
    /// still streaming, while the agent works and doesn't compact; nil when it isn't one. It keeps its id. Its clock is
    /// the running call's own (#1508), none while no call runs.
    static func liveRow(_ last: TranscriptRow?, of conversation: Conversation, activity: AgentActivity) -> TranscriptRow? {
        guard TurnActivityRules.shows(activity: activity, conversation: conversation), conversation.compaction?.active != true,
              let last
        else { return nil }
        let members: [ToolGroup.Member]
        switch last {
        case .toolGroup(let group): members = group.members
        case .tool(let tool) where joinsRun(last): members = [.tool(tool)]
        case .thinking(let id, let text, true):
            // Streaming is the turn's newest block: no "Thinking…" line over the activity row.
            return .toolGroup(ToolGroup(members: [.thought(id: id, text: text, isStreaming: true)], live: .init(startedAt: nil)))
        default: return nil
        }
        // A call an earlier turn left without a result is no part of this one, nor is a run an ended turn closed
        // (a short turn has no footer row to say so).
        guard members.contains(where: { $0.tool.map { !$0.isAbandoned } ?? false }),
              !turnEnded(after: members, in: conversation.items)
        else { return nil }
        let running = ToolGroup(members: members).runningTool
        return .toolGroup(ToolGroup(members: members, live: .init(startedAt: running?.startedAt)))
    }

    /// The rows after the conversation's own (`body`): the live activity row when `showingActivity` (#579) and `body`
    /// doesn't end in the live slot (#1316), queued
    /// prompts, the prompt being sent, then the daemon's exit row (not while one is being sent). Reads only `body`'s last turn, so a streamed chunk costs a turn, not the
    /// transcript.
    static func tail(
        of conversation: Conversation, activity: AgentActivity, after body: some RandomAccessCollection<TranscriptRow>,
        showingActivity: Bool, sending: UserMessage? = nil
    ) -> [TranscriptRow] {
        var rows: [TranscriptRow] = []
        if showingActivity, TurnActivityRules.shows(activity: activity, conversation: conversation), !isLiveSlot(body.last) {
            if let compaction = conversation.compaction, compaction.active {
                // The agent compacts (#910): the card, from the compaction's own start (the turn's when it has none). Also
                // under a finished footer: a requested compaction's turn has no prompt row of its own.
                rows.append(.activity(TurnActivity(status: .compacting, startedAt: compaction.startedAt ?? activity.turnStartedAt)))
            } else if !TurnActivityRules.endsFinished(body) {
                let status = TurnActivityRules.status(
                    for: body, streamingEmptyThought: streamsEmptyThought(conversation, activity: activity))
                rows.append(.activity(TurnActivity(status: status, startedAt: activity.turnStartedAt)))
            }
        }
        if let queue = conversation.queue {
            // An agent's own compaction prompts (#1333) are no one's message: the compaction notice is their only row.
            for item in queue.items where item.origin == nil {
                rows.append(.queued(item, paused: queue.paused))
                if let reply = TranscriptRow.quickReplyRow(to: item.id, item.quickReply, isQueued: true) { rows.append(reply) }
            }
        }
        if let sending { rows.append(.sending(trimmed(sending))) }
        if !activity.isTurnActive, sending == nil, let exit = activity.lastExit {
            // A crash already ends the transcript with its process exit row; don't show it twice.
            if let last = conversation.lastRecognizedItem, case .processExit = last.item {} else { rows.append(.agentExit(exit)) }
        }
        return rows
    }

    static func trimmed(_ message: UserMessage) -> UserMessage {
        var message = message
        message.text = message.text.trimmingBlankLines
        return message
    }

    /// Whether a turn ended after the newest of `members`' calls; reads back only as far as that call.
    private static func turnEnded(after members: [ToolGroup.Member], in items: [ConversationItem]) -> Bool {
        let ids = Set(members.compactMap { $0.tool?.id })
        let newest = items.reversed().lazy.compactMap { item -> Bool? in
            switch item {
            case .turnResult, .processExit: true
            default: toolIDs(in: item).contains(where: ids.contains) ? false : nil
            }
        }
        return newest.first { _ in true } ?? false
    }

    private static func isLiveSlot(_ row: TranscriptRow?) -> Bool {
        if case .toolGroup(let group)? = row { group.live != nil } else { false }
    }

    static func isEmptyThought(_ text: String) -> Bool { text.allSatisfy(\.isWhitespace) }

    /// Whether the block streaming now is a thought with no text: it has no row (#578), so `body` can't say so.
    static func streamsEmptyThought(_ conversation: Conversation, activity: AgentActivity) -> Bool {
        guard let offset = streamingOffset(in: conversation, activity: activity),
              case .assistant(let message) = conversation.items[offset],
              case .thinking(let text) = message.blocks.last
        else { return false }
        return isEmptyThought(text)
    }

    /// The item whose last block streams: the newest recognized one, while a turn runs and it is a reply.
    static func streamingOffset(in conversation: Conversation, activity: AgentActivity) -> Int? {
        guard activity.isTurnActive, let last = conversation.lastRecognizedItem, case .assistant = last.item else { return nil }
        return last.offset
    }

    /// Each finished turn's last finalized reply row made `forkable` (#147): the last `.text` with a `sentAt` before each
    /// `.prompt` that starts a turn, and the last one overall unless a turn is running. A reply without `sentAt` got no final line (an
    /// interrupted turn's streamed-only text), so the daemon may not have saved it: the turn's earlier finalized reply, if
    /// any, is its fork point instead. Top-level rows only: a subagent's rows live in `ToolRow.children`.
    static func markingForkPoints(_ rows: [TranscriptRow], isTurnActive: Bool) -> [TranscriptRow] {
        var rows = rows
        var lastReply: Int?
        func markLastReply() {
            if let index = lastReply, case let .text(id, text, isStreaming, sentAt, _) = rows[index] {
                rows[index] = .text(id: id, text: text, isStreaming: isStreaming, sentAt: sentAt, forkable: true)
            }
            lastReply = nil
        }
        for index in rows.indices {
            switch rows[index] {
            case .prompt where rows[index].startsTurn: markLastReply()
            case .text(_, _, _, .some, _): lastReply = index
            default: break
            }
        }
        if !isTurnActive { markLastReply() }
        return rows
    }

    /// The rows nested under a subagent's tool call (its own transcript); empty when the call isn't in the conversation.
    public static func subagentRows(
        from conversation: Conversation, toolUseID: String, activity: AgentActivity = AgentActivity(), groupingToolCalls: Bool = false
    ) -> [TranscriptRow] {
        children(of: toolUseID, in: rows(from: conversation, activity: activity, groupingToolCalls: groupingToolCalls)) ?? []
    }

    /// The rows nested under tool call `toolUseID`, searched through `rows` (groups' members too) and their nested
    /// rows; nil when absent.
    static func children(of toolUseID: String, in rows: [TranscriptRow]) -> [TranscriptRow]? {
        for row in rows {
            for tool in row.toolRows {
                if tool.id == toolUseID { return tool.children }
                if let found = children(of: toolUseID, in: tool.children) { return found }
            }
        }
        return nil
    }

    /// A row a run of the agent's work can take in (#1291): any call (edits and subagents too) and a thought. Only an
    /// answered question keeps its card and a generated image its picture (#1310): by name, so a result landing never
    /// moves a row in or out of a run.
    static func joinsRun(_ row: TranscriptRow) -> Bool {
        switch row {
        case .tool(let tool): tool.name != AnsweredQuestions.toolName && tool.kind != .imageGeneration
        case .thinking: true
        default: false
        }
    }

    /// `rows` with each run of consecutive `joinsRun` rows holding 2+ steps, one a call, made one `.toolGroup` (#580,
    /// #1291); a lone call as it was. A run ends at any other row (text, a notice, a prompt, a turn's end, an exit, an
    /// answered question): rows with no row (an empty thought, #578) never split one. Thoughts have no row of their own
    /// (#1508): with a call they are the group's steps; a run of thoughts alone has none, except a thought still
    /// streaming (the live slot says it).
    static func grouping(_ rows: [TranscriptRow]) -> [TranscriptRow] {
        var out: [TranscriptRow] = []
        out.reserveCapacity(rows.count)
        var run: [ToolGroup.Member] = []
        func endRun() {
            if run.count > 1, run.contains(where: { $0.tool != nil }) {
                out.append(.toolGroup(ToolGroup(members: run)))
            } else {
                for member in run {
                    if case .thought(_, _, false) = member { continue }
                    out.append(member.row)
                }
            }
            run = []
        }
        for row in rows {
            switch row {
            case .tool(let tool) where joinsRun(row): run.append(.tool(tool))
            case .thinking(let id, let text, let isStreaming): run.append(.thought(id: id, text: text, isStreaming: isStreaming))
            default:
                endRun()
                out.append(row)
            }
        }
        endRun()
        return out
    }

    /// The tool calls `item` makes, in block order.
    static func toolIDs(in item: ConversationItem) -> [String] {
        guard case .assistant(let message) = item else { return [] }
        var ids: [String] = []
        for case let .toolUse(use) in message.blocks { ids.append(use.id) }
        return ids
    }

    struct Context {
        let items: [ConversationItem]
        let results: [String: ToolResult]
        let activity: [String: ToolActivity]
        /// Offsets of the items nested under each tool call, in order.
        let children: [String: [Int]]
        let streamingOffset: Int?
        let base: Int
        /// The turn result the limit banner speaks for (`limitTurn`): no footer row.
        let limitTurn: Int?
        /// The newest notice naming each tool call in the conversation (#812, `AgentNotice.toolUseID`): shown on that
        /// call's row, never as a row of its own. A notice naming no call here stays a notice row.
        let denials: [String: AgentNotice]
        /// Group a subagent's runs of calls (`grouping`); the top level's own are grouped by the caller.
        let groupsToolCalls: Bool
        /// Top-level calls before this offset belong to ended turns (`endedTurnsOffset`).
        let endedTurnsOffset: Int
        /// Building the calls nested under an abandoned one: those without a result are abandoned too.
        var parentAbandoned = false
    }

    /// Items before this offset are in turns that ended: all of them while no turn runs, else those before the latest
    /// top-level prompt or turn end (`TurnActivityRules.status`'s boundary). `top` = the top-level item offsets, newest
    /// first.
    static func endedTurnsOffset(top: some Sequence<Int>, items: [ConversationItem], activity: AgentActivity) -> Int {
        guard activity.isTurnActive else { return items.count }
        return top.first {
            switch items[$0] {
            case .turnResult, .processExit: true
            case .user(let message): message.startsTurn
            default: false
            }
        } ?? 0
    }

    /// The turn result the limit banner speaks for: the latest turn's own error result (after the latest top-level
    /// prompt), so a successful turn (overage) or a previous turn's ordinary error keeps its footer. Its conditions are
    /// the banner's (`LimitBannerModel.bannerLimit`, `isActive(at:)`): it relies on the daemon clearing an expired
    /// limit; nothing here ages it. `top` = the top-level item offsets, newest first.
    static func limitTurn(
        top: some Sequence<Int>, items: [ConversationItem], activity: AgentActivity, now: Date
    ) -> Int? {
        guard !activity.isTurnActive, let limit = activity.limit, limit.isActive(at: now) else { return nil }
        guard let last = top.first(where: { if case .turnResult = items[$0] { true } else { false } }),
              case .turnResult(let result) = items[last], result.isError
        else { return nil }
        // Only the latest turn's own result: no top-level prompt after it.
        for offset in top {
            if offset <= last { break }
            if case .user(let message) = items[offset], message.startsTurn { return nil }
        }
        // A run of limited turns is one limit (#1398): the banner speaks for its first result, the rest have no footer.
        var first = last
        while result.hitLimit == true, let earlier = previousLimitResult(before: first, in: items) { first = earlier }
        return first
    }

    /// The hit-limit result just before the hit-limit result at `offset` in the same run (#1398): the same limit (equal,
    /// non-empty result text: Claude's names the reset, so another limit reads differently; compared, never parsed), with
    /// no top-level prompt, process exit or other turn result between them. A woken turn (a background task's
    /// notification) that ran into the same limit makes one; its result gets no footer, so the run shows one "Limit
    /// reset". Looks back only, within the loaded items (a prepended page is a full build).
    static func previousLimitResult(before offset: Int, in items: [ConversationItem]) -> Int? {
        guard case .turnResult(let later) = items[offset] else { return nil }
        let key = errorTextKey(later.text ?? "")
        guard !key.isEmpty else { return nil }
        for index in stride(from: offset - 1, through: 0, by: -1) {
            switch items[index] {
            case .user(let message) where message.startsTurn: return nil
            case .processExit: return nil
            case .turnResult(let result):
                return result.hitLimit == true && errorTextKey(result.text ?? "") == key ? index : nil
            default: continue
            }
        }
        return nil
    }

    /// Whether the top-level reply at `offset` ends on the error text of the turn it ends (a usage limit #1079, a
    /// failed sign-in): its last block is text equal to the failed result's, the result the very next item. That block
    /// gets no row; the turn's footer says it, or for a limit the banner, then "Limit reset". An interrupted turn's
    /// footer doesn't repeat its text, so its reply stays. Compared, never parsed: the UI doesn't know a provider's
    /// wording.
    static func hidesErrorReply(at offset: Int, in items: [ConversationItem]) -> Bool {
        guard offset + 1 < items.count, case .assistant(let message) = items[offset], message.parentToolUseID == nil,
              case .text(let text)? = message.blocks.last,
              case .turnResult(let result) = items[offset + 1], result.isError,
              result.hitLimit == true || !TurnFooterText.isInterrupt(result)
        else { return false }
        let reply = errorTextKey(text)
        return !reply.isEmpty && reply == errorTextKey(result.text ?? "")
    }

    /// Trimmed, curly apostrophes straightened: Claude's reply says "You’ve", its result "You've".
    private static func errorTextKey(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).replacing("\u{2019}", with: "'").replacing("\u{2018}", with: "'")
    }

    static func parentToolUseID(of item: ConversationItem) -> String? {
        switch item {
        case .user(let message): message.parentToolUseID
        case .assistant(let message): message.parentToolUseID
        default: nil
        }
    }

    /// The turn's last top-level reply's `sentAt` before the result at `offset` (nil: none, or an old transcript): a long turn's footer
    /// says when it ended. Reads the items, not the rows built so far, so the incremental build (one item at a time)
    /// agrees with the full one.
    static func lastReplyTime(before offset: Int, _ context: Context) -> Date? {
        for index in stride(from: offset - 1, through: 0, by: -1) {
            switch context.items[index] {
            case .user(let message) where message.startsTurn: return nil
            // A reply belongs to the turn result that follows it, not to a later one.
            case .turnResult: return nil
            case .assistant(let message) where message.parentToolUseID == nil:
                if let sentAt = message.sentAt { return sentAt }
            default: break
            }
        }
        return nil
    }

    /// The row id of the conversation item at absolute `index` that has none of its own (a turn's footer, an exit, a notice).
    static func itemRowID(_ index: Int) -> String { "item-\(index)" }

    /// `visited` holds the tool calls already expanded, so a tool id nested under itself (malformed output) can't recurse.
    static func build(_ offsets: some Sequence<Int>, _ context: Context, visited: inout Set<String>) -> [TranscriptRow] {
        var rows: [TranscriptRow] = []
        for offset in offsets {
            switch context.items[offset] {
            case .user(let message):
                if message.parentToolUseID == nil, message.isInterruptMarker { continue }
                rows.append(.prompt(trimmed(message)))
                if let reply = TranscriptRow.quickReplyRow(to: message.id, message.quickReply) { rows.append(reply) }
            case .assistant(let message):
                let hidden = hidesErrorReply(at: offset, in: context.items) ? message.blocks.count - 1 : nil
                for (index, block) in message.blocks.enumerated() where index != hidden {
                    let id = "\(message.id)#\(index)"
                    let streaming = context.streamingOffset == offset && index == message.blocks.count - 1
                    switch block {
                    case .text(let text): rows.append(.text(id: id, text: text, isStreaming: streaming, sentAt: message.sentAt))
                    case .thinking(let text):
                        // A thought with no text (a signature only, #578) gets no row; the activity row says it's thinking.
                        if isEmptyThought(text) { continue }
                        rows.append(.thinking(id: id, text: text.trimmingBlankLines, isStreaming: streaming))
                    case .toolUse(let use):
                        let result = context.results[use.id]
                        let isAbandoned = result == nil
                            && (context.parentAbandoned || message.parentToolUseID == nil && offset < context.endedTurnsOffset)
                        var inner = context
                        inner.parentAbandoned = isAbandoned
                        var nested = visited.insert(use.id).inserted
                            ? build(context.children[use.id] ?? [], inner, visited: &visited)
                            : []
                        if context.groupsToolCalls { nested = grouping(nested) }
                        rows.append(.tool(ToolRow(
                            id: use.id, name: use.name, input: use.input, result: result, children: nested,
                            activity: result == nil ? context.activity[use.id] : nil, denial: context.denials[use.id],
                            isAbandoned: isAbandoned, startedAt: message.sentAt
                        )))
                        // A subagent block has no body to say why: its reason follows it as a notice row.
                        if ToolSummary.isSubagent(use.name), let denial = context.denials[use.id] {
                            rows.append(.agentNotice(id: "\(use.id)#denial", denial))
                        }
                    case .other(let name): rows.append(.notice(id: id, .string(String(localized: "Unsupported content: \(name)", bundle: #bundle))))
                    }
                }
            case .turnResult(let result):
                let repeatsLimit = result.hitLimit == true && previousLimitResult(before: offset, in: context.items) != nil
                // Every turn ends in its footer: the turn fold (#1508) merges a quiet one in, or drops it with nothing to fold.
                if context.limitTurn != offset, !repeatsLimit {
                    rows.append(.turn(id: itemRowID(context.base + offset), result, at: lastReplyTime(before: offset, context)))
                }
            case .processExit(let exit): rows.append(.exit(id: itemRowID(context.base + offset), exit))
            case .unrecognized(let value): rows.append(.notice(id: itemRowID(context.base + offset), value))
            case .notice(let notice):
                if let id = notice.toolUseID, context.denials[id] != nil { continue }
                rows.append(.agentNotice(id: itemRowID(context.base + offset), notice))
            }
        }
        return rows
    }
}
