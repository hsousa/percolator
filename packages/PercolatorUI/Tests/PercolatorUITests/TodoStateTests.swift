import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite struct TodoStateTests {
    static func todoWrite(_ id: String, parent: String? = nil, _ items: [(String, String)]) -> ConversationItem {
        let todos = JSONValue.array(items.map { .object(["content": .string($0.0), "activeForm": .string($0.0), "status": .string($0.1)]) })
        return .assistant(AssistantMessage(id: id, parentToolUseID: parent, blocks: [.toolUse(ToolUse(id: id, name: "TodoWrite", input: .object(["todos": todos])))]))
    }

    @Test func theLatestTodoWriteWins() {
        let conversation = Conversation(items: [Self.todoWrite("a", [("x", "pending")]), Self.todoWrite("b", [("x", "completed"), ("y", "in_progress")])])
        let todos = TodoState.current(in: conversation)
        #expect(todos.map(\.content) == ["x", "y"])
        #expect(todos.map(\.status) == [.completed, .inProgress])
    }

    @Test func noTodoWriteMeansNoTodos() {
        #expect(TodoState.current(in: Conversation()).isEmpty)
    }

    @Test func unknownStatusesFallBackToPending() {
        let conversation = Conversation(items: [Self.todoWrite("a", [("x", "weird")])])
        #expect(TodoState.current(in: conversation).first?.status == .pending)
    }

    @Test func aSubagentsTodoWriteIsIgnored() {
        let nested = Self.todoWrite("s", parent: "task-1", [("sub", "pending")])
        let conversation = Conversation(items: [Self.todoWrite("a", [("main", "pending")]), nested])
        #expect(TodoState.current(in: conversation).map(\.content) == ["main"])
    }

    // MARK: - TaskCreate / TaskUpdate (Claude Code 2.1+)

    static func use(_ id: String, _ name: String, parent: String? = nil, _ input: [String: JSONValue]) -> ConversationItem {
        .assistant(AssistantMessage(id: id, parentToolUseID: parent, blocks: [.toolUse(ToolUse(id: id, name: name, input: .object(input)))]))
    }

    static func create(_ id: String, parent: String? = nil, _ subject: String, activeForm: String? = nil) -> ConversationItem {
        var input: [String: JSONValue] = ["subject": .string(subject), "description": .string("about \(subject)")]
        if let activeForm { input["activeForm"] = .string(activeForm) }
        return use(id, "TaskCreate", parent: parent, input)
    }

    static func update(_ id: String, parent: String? = nil, _ fields: [String: JSONValue]) -> ConversationItem {
        use(id, "TaskUpdate", parent: parent, fields)
    }

    static func results(_ pairs: [(String, String)], errors: Set<String> = []) -> [String: ToolResult] {
        Dictionary(uniqueKeysWithValues: pairs.map { ($0.0, ToolResult(toolUseID: $0.0, content: $0.1, isError: errors.contains($0.0), truncated: false)) })
    }

    @Test func taskCreateAndUpdateFoldWithIDsFromResults() {
        let conversation = Conversation(
            items: [
                Self.create("c1", "Write tests", activeForm: "Writing tests"), Self.create("c2", "Ship it"),
                Self.update("u1", ["taskId": .string("1"), "status": .string("completed")]),
                Self.update("u2", ["taskId": .string("2"), "status": .string("in_progress")]),
            ],
            toolResults: Self.results([
                ("c1", "Task #1 created successfully: Write tests"), ("c2", "Task #2 created successfully: Ship it"),
                ("u1", "Updated task #1 status"), ("u2", "Updated task #2 status"),
            ])
        )
        let todos = TodoState.current(in: conversation)
        #expect(todos.map(\.id) == ["1", "2"])
        #expect(todos.map(\.content) == ["Write tests", "Ship it"])
        #expect(todos.map(\.activeForm) == ["Writing tests", "Ship it"])
        #expect(todos.map(\.status) == [.completed, .inProgress])
    }

    @Test func taskUpdateAcceptsTheSnakeCaseIDAndNumbers() {
        let conversation = Conversation(
            items: [Self.create("c1", "a"), Self.create("c2", "b"),
                    Self.update("u1", ["task_id": .string("1"), "status": .string("in_progress")]),
                    Self.update("u2", ["taskId": .number(2), "status": .string("completed")])],
            toolResults: Self.results([("c1", "Task #1 created successfully: a"), ("c2", "Task #2 created successfully: b")])
        )
        #expect(TodoState.current(in: conversation).map(\.status) == [.inProgress, .completed])
    }

    @Test func deletedRemovesTheTask() {
        let conversation = Conversation(
            items: [Self.create("c1", "a"), Self.create("c2", "b"), Self.update("u1", ["taskId": .string("1"), "status": .string("deleted")])],
            toolResults: Self.results([("c1", "Task #1 created successfully: a"), ("c2", "Task #2 created successfully: b")])
        )
        #expect(TodoState.current(in: conversation).map(\.content) == ["b"])
    }

    @Test func anUpdateForAnUnknownIDIsIgnored() {
        let conversation = Conversation(
            items: [Self.create("c1", "a"), Self.update("u1", ["taskId": .string("9"), "status": .string("completed")])],
            toolResults: Self.results([("c1", "Task #1 created successfully: a")])
        )
        let todos = TodoState.current(in: conversation)
        #expect(todos.map(\.content) == ["a"])
        #expect(todos.map(\.status) == [.pending])
    }

    @Test func aCreateWithoutAResultYetIsSkipped() {
        let conversation = Conversation(items: [Self.create("c1", "a"), Self.create("c2", "b")], toolResults: Self.results([("c1", "Task #1 created successfully: a")]))
        #expect(TodoState.current(in: conversation).map(\.content) == ["a"])
    }

    @Test func aFailedCreateIsIgnored() {
        let conversation = Conversation(
            items: [Self.create("c1", "a"), Self.create("c2", "b"), Self.use("c3", "TaskCreate", ["tasks": .array([])])],
            toolResults: Self.results(
                [("c1", "Task #1 created successfully: a"), ("c2", "<tool_use_error>InputValidationError: bad</tool_use_error>"),
                 ("c3", "InputValidationError: subject is required")],
                errors: ["c3"]
            )
        )
        #expect(TodoState.current(in: conversation).map(\.content) == ["a"])
    }

    @Test func anUpdateCanRenameTheTask() {
        let conversation = Conversation(
            items: [Self.create("c1", "a"), Self.update("u1", ["taskId": .string("1"), "subject": .string("b"), "activeForm": .string("Doing b"), "status": .string("in_progress")])],
            toolResults: Self.results([("c1", "Task #1 created successfully: a")])
        )
        let todo = TodoState.current(in: conversation).first
        #expect(todo?.content == "b")
        #expect(todo?.activeForm == "Doing b")
        #expect(todo?.status == .inProgress)
    }

    @Test func theMechanismThatWroteLastWins() {
        let created = Self.results([("c1", "Task #1 created successfully: task")])
        let writeThenCreate = Conversation(items: [Self.todoWrite("w", [("todo", "pending")]), Self.create("c1", "task")], toolResults: created)
        #expect(TodoState.current(in: writeThenCreate).map(\.content) == ["todo", "task"])
        let createThenWrite = Conversation(items: [Self.create("c1", "task"), Self.todoWrite("w", [("todo", "pending")])], toolResults: created)
        let todos = TodoState.current(in: createThenWrite)
        #expect(todos.map(\.content) == ["todo"])
        #expect(todos.map(\.id) == [nil])
    }

    @Test func aSubagentsTaskCallsAreIgnored() {
        let conversation = Conversation(
            items: [Self.create("c1", "main"), Self.create("s1", parent: "agent-1", "sub"),
                    Self.update("s2", parent: "agent-1", ["taskId": .string("1"), "status": .string("completed")])],
            toolResults: Self.results([("c1", "Task #1 created successfully: main"), ("s1", "Task #1 created successfully: sub"), ("s2", "Updated task #1 status")])
        )
        let todos = TodoState.current(in: conversation)
        #expect(todos.map(\.content) == ["main"])
        #expect(todos.map(\.status) == [.pending])
    }

    @Test func runningSubagentsCountOnTheLastInProgressItem() {
        let items = [
            Self.todoWrite("w", [("a", "in_progress"), ("b", "in_progress"), ("c", "pending")]),
            Self.use("t1", "Agent", ["description": .string("one")]), Self.use("t2", "Task", ["description": .string("two")]),
            Self.use("t3", "Agent", ["description": .string("done")]), Self.use("n1", "Agent", parent: "t1", ["description": .string("nested")]),
        ]
        let running = TodoState.current(in: Conversation(items: items, toolResults: Self.results([("t3", "finished")])))
        #expect(running.map(\.runningWork) == [0, 2, 0])
        let finished = TodoState.current(in: Conversation(items: items, toolResults: Self.results([("t1", "x"), ("t2", "y"), ("t3", "z")])))
        #expect(finished.map(\.runningWork) == [0, 0, 0])
        // An idle or interrupted turn leaves subagents without results, but nothing is running.
        let idle = TodoState.current(in: Conversation(items: items), isTurnActive: false)
        #expect(idle.map(\.runningWork) == [0, 0, 0])
    }

    @Test func runningSubagentsWithoutAnInProgressItemShowNowhere() {
        let items = [Self.todoWrite("w", [("a", "pending"), ("b", "completed")]), Self.use("t1", "Agent", ["description": .string("one")])]
        #expect(TodoState.current(in: Conversation(items: items)).map(\.runningWork) == [0, 0])
    }

    @Test func theRunningCaptionIsPluralised() {
        #expect(TodoStrip.runningCaption(1) == "1 running task")
        #expect(TodoStrip.runningCaption(3) == "3 running tasks")
    }
}
