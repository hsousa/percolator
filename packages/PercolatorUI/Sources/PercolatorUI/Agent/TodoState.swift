import PercolatorProtocol

public struct TodoItem: Equatable, Sendable {
    public enum Status: String, Equatable, Sendable {
        case pending, inProgress = "in_progress", completed
    }
    public let content: String
    public let activeForm: String
    public let status: Status
}

/// The agent's todo list: the input of its most recent `TodoWrite` call.
public enum TodoState {
    public static func current(in conversation: Conversation) -> [TodoItem] {
        for item in conversation.items.reversed() {
            // A subagent's own TodoWrite (it has a parent tool call) is not the main agent's list.
            guard case let .assistant(message) = item, message.parentToolUseID == nil else { continue }
            for block in message.blocks.reversed() {
                if case let .toolUse(use) = block, use.name == "TodoWrite" { return items(in: use.input) }
            }
        }
        return []
    }

    static func items(in input: JSONValue) -> [TodoItem] {
        (input["todos"]?.arrayValue ?? []).compactMap { value in
            guard let content = value["content"]?.stringValue else { return nil }
            return TodoItem(
                content: content, activeForm: value["activeForm"]?.stringValue ?? content,
                status: value["status"]?.stringValue.flatMap(TodoItem.Status.init(rawValue:)) ?? .pending
            )
        }
    }
}
