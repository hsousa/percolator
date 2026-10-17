import Foundation
import PercolatorClient
import PercolatorProtocol

public enum TranscriptBuilder {
    /// `activity` comes from the daemon: only a running turn streams, and an abnormal end the transcript doesn't show
    /// (launch failure, daemon restart) gets an exit row with Retry.
    /// Item rows are keyed by absolute index (`Conversation.baseIndex` + offset), so prepending an older page keeps every row's id.
    public static func rows(from conversation: Conversation, activity: AgentActivity = AgentActivity()) -> [TranscriptRow] {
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
        let context = Context(results: conversation.toolResults, children: children, streamingOffset: streamingOffset, base: conversation.baseIndex)
        var visited = Set<String>()
        var rows = build(top, context, visited: &visited)
        if !activity.isTurnActive, let exit = activity.lastExit {
            // A crash already ends the transcript with its process exit row; don't show it twice.
            if let last, case .processExit = last.item {} else { rows.append(.agentExit(exit)) }
        }
        return rows
    }

    private struct Context {
        let results: [String: ToolResult]
        let children: [String: [(offset: Int, item: ConversationItem)]]
        let streamingOffset: Int?
        let base: Int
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
                    case .text(let text): rows.append(.text(id: id, text: text, isStreaming: streaming))
                    case .thinking(let text): rows.append(.thinking(id: id, text: text, isStreaming: streaming))
                    case .toolUse(let use):
                        let nested = visited.insert(use.id).inserted
                            ? build(context.children[use.id] ?? [], context, visited: &visited)
                            : []
                        rows.append(.tool(ToolRow(id: use.id, name: use.name, input: use.input, result: context.results[use.id], children: nested)))
                    case .other(let name): rows.append(.notice(id: id, .string(String(localized: "Unsupported content: \(name)", bundle: #bundle))))
                    }
                }
            case .turnResult(let result): rows.append(.turn(id: "item-\(context.base + offset)", result))
            case .processExit(let exit): rows.append(.exit(id: "item-\(context.base + offset)", exit))
            case .unrecognized(let value): rows.append(.notice(id: "item-\(context.base + offset)", value))
            }
        }
        return rows
    }
}
