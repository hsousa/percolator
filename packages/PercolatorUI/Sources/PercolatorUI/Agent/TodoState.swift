import PercolatorProtocol

public struct TodoItem: Equatable, Sendable {
    public enum Status: String, Equatable, Sendable {
        case pending, inProgress = "in_progress", completed
    }
    public var content: String
    public var activeForm: String
    public var status: Status
    /// The task's id for a `TaskCreate` task; nil for a `TodoWrite` item.
    public var id: String?
}

/// The main agent's task list, folded in order from `TodoWrite` (replaces the whole list) and
/// `TaskCreate`/`TaskUpdate` (Claude Code 2.1+: append one task, patch or delete one), so whichever wrote last wins.
public enum TodoState {
    public static func current(in conversation: Conversation) -> [TodoItem] {
        var todos: [TodoItem] = []
        for item in conversation.items {
            // A subagent's own calls (they have a parent tool call) are not the main agent's list.
            guard case let .assistant(message) = item, message.parentToolUseID == nil else { continue }
            for case let .toolUse(use) in message.blocks {
                switch use.name {
                case "TodoWrite":
                    todos = items(in: use.input)
                case "TaskCreate":
                    if let task = created(use, result: conversation.toolResults[use.id]) { todos.append(task) }
                case "TaskUpdate":
                    apply(use.input, to: &todos)
                default:
                    break
                }
            }
        }
        return todos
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

    /// A `TaskUpdate`/`TaskGet` id: `taskId` or `task_id` (both occur), a string or a number.
    static func taskID(in input: JSONValue) -> String? {
        let value = input["taskId"] ?? input["task_id"]
        return value?.stringValue ?? value?.intValue.map(String.init)
    }

    /// The id isn't in the input, only in a successful result: "Task #<id> created successfully: <subject>".
    private static func created(_ use: ToolUse, result: ToolResult?) -> TodoItem? {
        guard let result, !result.isError, let subject = use.input["subject"]?.stringValue,
              let match = result.content.firstMatch(of: /^Task #(\w+) created/) else { return nil }
        return TodoItem(content: subject, activeForm: use.input["activeForm"]?.stringValue ?? subject, status: .pending, id: String(match.1))
    }

    /// Patches the task the update names (an unknown id is ignored); status `deleted` removes it.
    private static func apply(_ input: JSONValue, to todos: inout [TodoItem]) {
        guard let id = taskID(in: input), let index = todos.firstIndex(where: { $0.id == id }) else { return }
        let status = input["status"]?.stringValue
        if status == "deleted" {
            todos.remove(at: index)
            return
        }
        if let status = status.flatMap(TodoItem.Status.init(rawValue:)) { todos[index].status = status }
        if let subject = input["subject"]?.stringValue {
            // An active form that defaulted to the subject follows it.
            if todos[index].activeForm == todos[index].content { todos[index].activeForm = subject }
            todos[index].content = subject
        }
        if let activeForm = input["activeForm"]?.stringValue { todos[index].activeForm = activeForm }
    }
}
