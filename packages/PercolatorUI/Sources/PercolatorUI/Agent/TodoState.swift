import PercolatorProtocol

public struct TodoItem: Hashable, Sendable {
    public enum Status: String, Hashable, Sendable {
        case pending, inProgress = "in_progress", completed
    }
    public var content: String
    public var activeForm: String
    public var status: Status
    /// The task's id for a `TaskCreate` task; nil for a `TodoWrite` item.
    public var id: String?

    public init(content: String, activeForm: String, status: Status, id: String? = nil) {
        self.content = content
        self.activeForm = activeForm
        self.status = status
        self.id = id
    }
}

/// What the task card shows (#363): one card, the transcript's last row while the list has tasks. Once every task is
/// done, the next prompt sent dismisses it.
public struct TodoPlacement: Hashable, Sendable {
    public var items: [TodoItem]

    public init(items: [TodoItem]) { self.items = items }

    /// The card for `items`; nil when there is none to show (no tasks, or all done and a prompt sent since the list's
    /// last change: `promptSince`).
    static func make(items: [TodoItem], promptSince: Bool) -> TodoPlacement? {
        guard !items.isEmpty else { return nil }
        if promptSince, items.allSatisfy({ $0.status == .completed }) { return nil }
        return TodoPlacement(items: items)
    }
}

/// The main agent's task list, folded in order from `TodoWrite` (replaces the whole list) and
/// `TaskCreate`/`TaskUpdate` (Claude Code 2.1+: append one task, patch or delete one), so whichever wrote last wins.
public enum TodoState {
    public static func current(in conversation: Conversation) -> [TodoItem] { scan(conversation).todos }

    /// The task card in `conversation` (`TodoPlacement`), scanning every item: the reference `IncrementalTodos` keeps.
    static func placement(in conversation: Conversation) -> TodoPlacement? {
        let scanned = scan(conversation)
        let promptSince = scanned.lastCall.map { firstPrompt(in: conversation.items[($0 + 1)...]) != nil } ?? false
        return TodoPlacement.make(items: scanned.todos, promptSince: promptSince)
    }

    /// The first top-level prompt in `items` (a subagent's prompt has a parent call): its message id.
    static func firstPrompt(in items: some Collection<ConversationItem>) -> String? {
        for case .user(let message) in items where message.parentToolUseID == nil { return message.id }
        return nil
    }

    /// The list, the `TaskCreate` calls it read the results of (a later result can change it: `IncrementalTodos`) and
    /// the offset of the last item holding a list call (where the card's turn is).
    static func scan(_ conversation: Conversation) -> (todos: [TodoItem], createIDs: Set<String>, lastCall: Int?) {
        var todos: [TodoItem] = []
        var createIDs = Set<String>()
        var lastCall: Int?
        for (offset, item) in conversation.items.enumerated() {
            let uses = calls(in: item)
            if !uses.isEmpty { lastCall = offset }
            for use in uses {
                switch use.name {
                case "TodoWrite":
                    todos = items(in: use.input)
                case "TaskCreate":
                    createIDs.insert(use.id)
                    if let task = created(use, result: conversation.toolResults[use.id]) { todos.append(task) }
                default:
                    apply(use.input, to: &todos)
                }
            }
        }
        return (todos, createIDs, lastCall)
    }

    /// The main agent's list calls in `item`, in order. A subagent's own calls (they have a parent tool call) are not the
    /// main agent's list.
    static func calls(in item: ConversationItem) -> [ToolUse] {
        guard case let .assistant(message) = item, message.parentToolUseID == nil else { return [] }
        return message.blocks.compactMap { block in
            guard case let .toolUse(use) = block, toolNames.contains(use.name) else { return nil }
            return use
        }
    }

    static let toolNames: Set<String> = ["TodoWrite", "TaskCreate", "TaskUpdate"]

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
