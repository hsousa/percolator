import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #586: a running tool's row says what the agent reported about it (`Conversation.toolActivity`).
@Suite(.timeLimit(.minutes(1))) struct ToolActivityTextTests {
    private func conversation(activity: [String: ToolActivity], result: ToolResult? = nil) -> Conversation {
        let use = ToolUse(id: "t", name: "Bash", input: .object(["command": .string("make")]))
        return Conversation(
            items: [.assistant(AssistantMessage(id: "m", parentToolUseID: nil, blocks: [.toolUse(use)]))],
            toolResults: result.map { ["t": $0] } ?? [:], toolActivity: activity
        )
    }

    private func tool(_ rows: [TranscriptRow]) -> ToolRow? {
        guard case let .tool(tool)? = rows.first else { return nil }
        return tool
    }

    @Test func aRunningToolsRowCarriesItsActivity() {
        let activity = ToolActivity(toolUseID: "t", elapsedSeconds: 120)
        #expect(tool(TranscriptBuilder.rows(from: conversation(activity: ["t": activity])))?.activity == activity)
        #expect(tool(TranscriptBuilder.rows(from: conversation(activity: [:])))?.activity == nil)
    }

    @Test func aFinishedToolsRowIgnoresAStaleActivity() {
        let result = ToolResult(toolUseID: "t", content: "ok", isError: false, truncated: false)
        let rows = TranscriptBuilder.rows(from: conversation(activity: ["t": ToolActivity(toolUseID: "t", elapsedSeconds: 30)], result: result))
        #expect(tool(rows)?.activity == nil)
    }

    @Test func anActivityChangeRedrawsTheRow() {
        let first = TranscriptItem.row(.tool(ToolRow(id: "t", name: "Bash", input: .null, result: nil, children: [])))
        let second = TranscriptItem.row(.tool(ToolRow(
            id: "t", name: "Bash", input: .null, result: nil, children: [], activity: ToolActivity(toolUseID: "t", elapsedSeconds: 30)
        )))
        let third = TranscriptItem.row(.tool(ToolRow(
            id: "t", name: "Bash", input: .null, result: nil, children: [], activity: ToolActivity(toolUseID: "t", elapsedSeconds: 60)
        )))
        #expect(first.contentVersion != second.contentVersion)
        #expect(second.contentVersion != third.contentVersion)
    }

    @Test(arguments: [
        (ToolActivity(toolUseID: "t"), nil),
        (ToolActivity(toolUseID: "t", elapsedSeconds: 0), "Running… 0s"),
        (ToolActivity(toolUseID: "t", elapsedSeconds: 45), "Running… 45s"),
        (ToolActivity(toolUseID: "t", elapsedSeconds: 60), "Running… 1m"),
        (ToolActivity(toolUseID: "t", elapsedSeconds: 3599), "Running… 59m"),
        (ToolActivity(toolUseID: "t", elapsedSeconds: 3600), "Running… 1h"),
        (ToolActivity(toolUseID: "t", elapsedSeconds: 3900), "Running… 1h 5m"),
        (ToolActivity(toolUseID: "t", elapsedSeconds: 30, checkingPermission: true), "Checking permission…"),
        (ToolActivity(toolUseID: "t", elapsedSeconds: 30, checkingPermission: false), "Running… 30s"),
    ] as [(ToolActivity, String?)])
    func label(_ activity: ToolActivity, _ expected: String?) {
        #expect(ToolActivityText.label(activity) == expected)
    }

    @Test func noActivityHasNoLabel() {
        #expect(ToolActivityText.label(nil) == nil)
    }
}
