import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct SubagentSummaryTests {
    static func tool(children: [TranscriptRow], result: Bool) -> ToolRow {
        ToolRow(id: "t", name: "Task", input: .object(["description": .string("code-reviewer"), "subagent_type": .string("code-reviewer")]),
                result: result ? ToolResult(toolUseID: "t", content: "ok", isError: false, truncated: false) : nil, children: children)
    }
    static let inner = TranscriptRow.tool(ToolRow(id: "i", name: "Read", input: .null, result: nil, children: []))

    @Test func countsNestedToolsAndShowsState() {
        #expect(SubagentSummary.text(for: Self.tool(children: [Self.inner, Self.inner, Self.inner], result: true)) == "code-reviewer · 3 tools · done")
        #expect(SubagentSummary.text(for: Self.tool(children: [Self.inner], result: false)) == "code-reviewer · 1 tool · running")
    }

    @Test func anUnnamedSubagentShowsOnlyItsCounts() {
        // The row's label already reads "Subagent"; the summary must not repeat it.
        let tool = ToolRow(id: "t", name: "Task", input: .object([:]), result: nil, children: [])
        #expect(SubagentSummary.text(for: tool) == "0 tools · running")
    }
}
