import Foundation
@testable import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #638: the todo strip's list follows the conversation without scanning every item on each streamed chunk.
@MainActor @Suite(.timeLimit(.minutes(1))) struct IncrementalTodosTests {
    typealias Driver = IncrementalTranscriptTests.Driver
    typealias T = IncrementalTranscriptTests

    static func todoWrite(_ id: String, _ contents: [String]) -> ContentBlock {
        .toolUse(ToolUse(id: id, name: "TodoWrite", input: .object([
            "todos": .array(contents.map { .object(["content": .string($0), "status": .string("pending")]) })
        ])))
    }
    static func taskCreate(_ id: String, _ subject: String) -> ContentBlock {
        .toolUse(ToolUse(id: id, name: "TaskCreate", input: .object(["subject": .string(subject)])))
    }
    static func created(_ toolID: String, task: String) -> AgentEvent {
        .toolResult(ToolResult(toolUseID: toolID, content: "Task #\(task) created successfully", isError: false, truncated: false))
    }

    static func build(_ driver: Driver, _ todos: IncrementalTodos) -> [TodoItem] {
        todos.placement(from: driver.conversation, revision: driver.journal.revision, changes: driver.journal.changes(since: todos.revision))?.items ?? []
    }

    @Test func aScriptedConversationMatchesTheFullScanAtEveryStep() {
        var driver = Driver()
        let todos = IncrementalTodos()
        func step(_ events: AgentEvent..., sourceLocation: SourceLocation = #_sourceLocation) {
            for event in events { driver.apply(event) }
            driver.publish()
            #expect(Self.build(driver, todos) == (TodoState.placement(in: driver.conversation)?.items ?? []), sourceLocation: sourceLocation)
        }
        step(T.user("u0"))
        step(T.start("m0"), T.block("m0", 0, .text("")), T.delta("m0", 0, "planning"))
        step(T.block("m0", 1, Self.todoWrite("w0", ["one", "two"])))
        step(T.final("m0", [.text("planning"), Self.todoWrite("w0", ["one", "two"])]))
        step(T.result("w0"))
        step(T.start("m1"), T.block("m1", 0, Self.taskCreate("c0", "three")))
        // The created task only counts once its result names it.
        step(Self.created("c0", task: "7"))
        step(T.user("s0", parent: "agent"), T.start("sub", parent: "agent"))
        step(T.final("sub", parent: "agent", [Self.todoWrite("w1", ["subagent's own"])]))
        step(T.start("m2"), T.block("m2", 0, .text("")), T.delta("m2", 0, "done"), T.turn())
        step(T.start("m3"), T.block("m3", 0, Self.todoWrite("w2", ["replaced"])))
        step(.conversationCleared)
        #expect(todos.placement(from: driver.conversation, revision: driver.journal.revision, changes: nil) == nil)
    }

    @Test func aStreamedChunkScansNothing() {
        var driver = Driver()
        let todos = IncrementalTodos()
        driver.apply(T.user("u0"))
        driver.apply(T.start("m0"))
        driver.apply(T.block("m0", 0, Self.todoWrite("w0", ["one"])))
        driver.apply(T.start("m1"))
        driver.apply(T.block("m1", 0, .text("")))
        driver.publish()
        #expect(Self.build(driver, todos).map(\.content) == ["one"])
        let scans = todos.scans
        for _ in 0 ..< 20 {
            driver.apply(T.delta("m1", 0, "x"))
            driver.publish()
            #expect(Self.build(driver, todos).map(\.content) == ["one"])
        }
        #expect(todos.scans == scans)
    }

    @Test func theSameRevisionIsServedFromTheCache() {
        var driver = Driver()
        let todos = IncrementalTodos()
        driver.apply(T.start("m0"))
        driver.apply(T.block("m0", 0, Self.todoWrite("w0", ["one"])))
        driver.publish()
        _ = Self.build(driver, todos)
        let scans = todos.scans
        #expect(Self.build(driver, todos).map(\.content) == ["one"])
        #expect(todos.scans == scans)
    }

    @Test func unknownChangesScanAgain() {
        var driver = Driver()
        let todos = IncrementalTodos()
        driver.apply(T.start("m0"))
        driver.apply(T.block("m0", 0, Self.todoWrite("w0", ["one"])))
        driver.publish()
        _ = Self.build(driver, todos)
        var replaced = Conversation()
        replaced.apply(T.start("m9"))
        replaced.apply(T.block("m9", 0, Self.todoWrite("w9", ["from snapshot"])))
        driver.reset(to: replaced)
        driver.publish()
        #expect(Self.build(driver, todos).map(\.content) == ["from snapshot"])
    }

    @Test func anotherSessionScansItsOwnConversation() async {
        let todos = IncrementalTodos()
        let a = AgentSession(agent: AgentID(host: HostID(rawValue: "h"), local: "a"), source: { nil })
        let b = AgentSession(agent: AgentID(host: HostID(rawValue: "h"), local: "b"), source: { nil })
        _ = todos.placement(for: a)
        let scans = todos.scans
        _ = todos.placement(for: b)
        #expect(todos.scans == scans + 1)
        _ = todos.placement(for: b)
        #expect(todos.scans == scans + 1)
    }
}
