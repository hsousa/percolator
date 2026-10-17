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
}
