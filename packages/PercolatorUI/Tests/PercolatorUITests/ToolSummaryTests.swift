import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite struct ToolSummaryTests {
    static func tool(_ name: String, _ input: [String: JSONValue], result: String? = nil, error: Bool = false) -> ToolRow {
        ToolRow(id: "t", name: name, input: .object(input), result: result.map { ToolResult(toolUseID: "t", content: $0, isError: error, truncated: false) }, children: [])
    }

    @Test func bashShowsTheFirstCommandLineAndResultStatus() {
        let running = ToolSummary(Self.tool("Bash", ["command": .string("swift test\nmore")]))
        #expect(running.symbol == "terminal")
        #expect(running.title == "swift test")
        #expect(running.status == .running)
        let failed = ToolSummary(Self.tool("Bash", ["command": .string("false")], result: "boom", error: true))
        #expect(failed.status == .failure)
        #expect(failed.trailing == "failed")
        let ok = ToolSummary(Self.tool("Bash", ["command": .string("ls")], result: "a\nb\nc"))
        #expect(ok.trailing == "3 lines")
        #expect(!ok.expandsByDefault)
    }

    @Test func readShowsTheFileNameAndLineCount() {
        let summary = ToolSummary(Self.tool("Read", ["file_path": .string("/src/App.swift")], result: "1\n2\n3\n4"))
        #expect(summary.title == "Read App.swift")
        #expect(summary.trailing == "4 lines")
    }

    @Test func editCountsAddedAndRemovedLinesAndExpandsWhenSmall() {
        let edit = ToolSummary(Self.tool("Edit", ["file_path": .string("/a/b.swift"), "old_string": .string("a\nb"), "new_string": .string("a\nc\nd")], result: "ok"))
        #expect(edit.title == "Edit b.swift")
        #expect(edit.trailing == "+2 −1")
        #expect(edit.expandsByDefault)
        let big = String(repeating: "x\n", count: 30)
        let large = ToolSummary(Self.tool("Edit", ["file_path": .string("/a"), "old_string": .string(""), "new_string": .string(big)], result: "ok"))
        #expect(!large.expandsByDefault)
    }

    @Test func grepGlobAndUnknownToolsGetGenericTiles() {
        #expect(ToolSummary(Self.tool("Grep", ["pattern": .string("TODO")])).title == "Grep TODO")
        #expect(ToolSummary(Self.tool("Glob", ["pattern": .string("**/*.swift")])).symbol == "folder")
        let unknown = ToolSummary(Self.tool("Mystery", [:]))
        #expect(unknown.symbol == "wrench.and.screwdriver")
        #expect(unknown.title == "Mystery")
    }

    @Test func todoWriteReportsProgress() {
        let todos: JSONValue = .array([
            .object(["content": .string("a"), "activeForm": .string("A"), "status": .string("completed")]),
            .object(["content": .string("b"), "activeForm": .string("B"), "status": .string("pending")]),
        ])
        let summary = ToolSummary(Self.tool("TodoWrite", ["todos": todos], result: "ok"))
        #expect(summary.title == "Updated todos")
        #expect(summary.trailing == "1/2 done")
    }

    @Test func taskToolsGetOneLineSummaries() {
        let create = ToolSummary(Self.tool("TaskCreate", ["subject": .string("Write tests"), "description": .string("d")], result: "Task #1 created successfully: Write tests"))
        #expect(create.symbol == "checklist")
        #expect(create.title == "Created task: Write tests")
        let update = ToolSummary(Self.tool("TaskUpdate", ["taskId": .string("3"), "status": .string("in_progress")], result: "Updated task #3 status"))
        #expect(update.symbol == "checklist")
        #expect(update.title == "Task #3 → in progress")
        let snake = ToolSummary(Self.tool("TaskUpdate", ["task_id": .number(4), "status": .string("completed")]))
        #expect(snake.title == "Task #4 → completed")
        let deleted = ToolSummary(Self.tool("TaskUpdate", ["taskId": .string("2"), "status": .string("deleted")]))
        #expect(deleted.title == "Deleted task #2")
        #expect(ToolSummary(Self.tool("TaskList", [:])).title == "Listed tasks")
        #expect(ToolSummary(Self.tool("TaskGet", ["taskId": .string("5")])).title == "Read task #5")
    }
}
