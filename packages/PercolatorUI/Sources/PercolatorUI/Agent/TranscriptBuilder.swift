import Foundation
import PercolatorClient
import PercolatorProtocol

public enum TranscriptBuilder {
    /// Queued prompts (`Conversation.queue`) follow the built rows in queue order, before the daemon's exit row.
    /// `activity` comes from the daemon: only a running turn streams, and an abnormal end the transcript doesn't show
    /// (launch failure, daemon restart) gets an exit row with Retry.
    /// Item rows are keyed by absolute index (`Conversation.baseIndex` + offset), so prepending an older page keeps every row's id.
    /// An idle agent's usage limit still in force at `now` labels the latest turn's error result (the turn that hit it;
    /// the daemon clears the limit when the next turn starts), never an older one.
    /// `markingForkPoints` marks each finished turn's last reply (`markingForkPoints(_:isTurnActive:)`); the agent surface
    /// passes true.
    public static func rows(
        from conversation: Conversation, activity: AgentActivity = AgentActivity(), now: Date = .now,
        markingForkPoints: Bool = false
    ) -> [TranscriptRow] {
        let signpost = Perf.transcript.beginInterval(Perf.Name.transcriptRows, id: Perf.transcript.makeSignpostID())
        defer { Perf.transcript.endInterval(Perf.Name.transcriptRows, signpost) }
        var toolIDs = Set<String>()
        for case let .assistant(message) in conversation.items {
            for case let .toolUse(use) in message.blocks { toolIDs.insert(use.id) }
        }
        var children: [String: [(offset: Int, item: ConversationItem)]] = [:]
        var top: [(offset: Int, item: ConversationItem)] = []
        for (offset, item) in conversation.items.enumerated() {
            if let parent = parentToolUseID(of: item), toolIDs.contains(parent) {
                children[parent, default: []].append((offset, item))
            } else {
                top.append((offset, item))
            }
        }
        let last = conversation.lastRecognizedItem
        var streamingOffset: Int?
        if activity.isTurnActive, let last, case .assistant = last.item { streamingOffset = last.offset }
        let limitTurn = Self.limitTurn(in: top, activity: activity, now: now)
        let context = Context(
            results: conversation.toolResults, activity: conversation.toolActivity, children: children, streamingOffset: streamingOffset,
            base: conversation.baseIndex, limitTurn: limitTurn
        )
        var visited = Set<String>()
        var rows = build(top, context, visited: &visited)
        if markingForkPoints { rows = Self.markingForkPoints(rows, isTurnActive: activity.isTurnActive) }
        if let queue = conversation.queue {
            rows.append(contentsOf: queue.items.map { .queued($0, paused: queue.paused) })
        }
        if !activity.isTurnActive, let exit = activity.lastExit {
            // A crash already ends the transcript with its process exit row; don't show it twice.
            if let last, case .processExit = last.item {} else { rows.append(.agentExit(exit)) }
        }
        return rows
    }

    /// Each finished turn's last finalized reply row made `forkable` (#147): the last `.text` with a `sentAt` before each
    /// `.prompt`, and the last one overall unless a turn is running. A reply without `sentAt` got no final line (an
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
            case .prompt: markLastReply()
            case .text(_, _, _, .some, _): lastReply = index
            default: break
            }
        }
        if !isTurnActive { markLastReply() }
        return rows
    }

    /// The rows nested under a subagent's tool call (its own transcript); empty when the call isn't in the conversation.
    public static func subagentRows(from conversation: Conversation, toolUseID: String) -> [TranscriptRow] {
        func find(in rows: [TranscriptRow]) -> [TranscriptRow]? {
            for case let .tool(tool) in rows {
                if tool.id == toolUseID { return tool.children }
                if let found = find(in: tool.children) { return found }
            }
            return nil
        }
        return find(in: rows(from: conversation)) ?? []
    }

    private struct Context {
        let results: [String: ToolResult]
        let activity: [String: ToolActivity]
        let children: [String: [(offset: Int, item: ConversationItem)]]
        let streamingOffset: Int?
        let base: Int
        let limitTurn: (offset: Int, limit: AgentLimit)?
    }

    /// The turn result the usage limit labels: the latest turn's own error result (after the latest top-level prompt),
    /// so a successful turn (overage) or a previous turn's ordinary error keeps its footer. It relies on the daemon
    /// clearing an expired limit (and `isActive(at:)` for one not cleared yet); nothing here ages it.
    private static func limitTurn(
        in top: [(offset: Int, item: ConversationItem)], activity: AgentActivity, now: Date
    ) -> (offset: Int, limit: AgentLimit)? {
        guard !activity.isTurnActive, let limit = activity.limit, limit.isActive(at: now) else { return nil }
        let lastPrompt = top.last { if case .user(let message) = $0.item { message.parentToolUseID == nil } else { false } }?.offset
        guard let last = top.last(where: { if case .turnResult = $0.item { true } else { false } }),
              case .turnResult(let result) = last.item, result.isError,
              lastPrompt.map({ last.offset > $0 }) ?? true
        else { return nil }
        return (last.offset, limit)
    }

    private static func parentToolUseID(of item: ConversationItem) -> String? {
        switch item {
        case .user(let message): message.parentToolUseID
        case .assistant(let message): message.parentToolUseID
        default: nil
        }
    }

    /// `visited` holds the tool calls already expanded, so a tool id nested under itself (malformed output) can't recurse.
    private static func build(
        _ items: [(offset: Int, item: ConversationItem)], _ context: Context, visited: inout Set<String>
    ) -> [TranscriptRow] {
        var rows: [TranscriptRow] = []
        for (offset, item) in items {
            switch item {
            case .user(let message):
                rows.append(.prompt(message))
            case .assistant(let message):
                for (index, block) in message.blocks.enumerated() {
                    let id = "\(message.id)#\(index)"
                    let streaming = context.streamingOffset == offset && index == message.blocks.count - 1
                    switch block {
                    case .text(let text): rows.append(.text(id: id, text: text, isStreaming: streaming, sentAt: message.sentAt))
                    case .thinking(let text): rows.append(.thinking(id: id, text: text, isStreaming: streaming))
                    case .toolUse(let use):
                        let nested = visited.insert(use.id).inserted
                            ? build(context.children[use.id] ?? [], context, visited: &visited)
                            : []
                        let result = context.results[use.id]
                        rows.append(.tool(ToolRow(
                            id: use.id, name: use.name, input: use.input, result: result, children: nested,
                            activity: result == nil ? context.activity[use.id] : nil
                        )))
                    case .other(let name): rows.append(.notice(id: id, .string(String(localized: "Unsupported content: \(name)", bundle: #bundle))))
                    }
                }
            case .turnResult(let result):
                let limit = context.limitTurn.flatMap { $0.offset == offset ? $0.limit : nil }
                rows.append(.turn(id: "item-\(context.base + offset)", result, limit: limit))
            case .processExit(let exit): rows.append(.exit(id: "item-\(context.base + offset)", exit))
            case .unrecognized(let value): rows.append(.notice(id: "item-\(context.base + offset)", value))
            case .notice(let notice): rows.append(.agentNotice(id: "item-\(context.base + offset)", notice))
            }
        }
        return rows
    }
}
