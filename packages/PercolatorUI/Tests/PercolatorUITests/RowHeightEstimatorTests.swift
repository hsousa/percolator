import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite struct RowHeightEstimatorTests {
    private func text(_ body: String) -> TranscriptItem { .row(.text(id: "t", text: body, isStreaming: false)) }
    private func estimate(_ item: TranscriptItem, _ width: Double = 700) -> Double {
        RowHeightEstimator.height(for: item, width: width)
    }

    private func tool(_ name: String, input: JSONValue = .object([:]), result: String? = nil) -> TranscriptItem {
        .row(.tool(ToolRow(id: "k", name: name, input: input,
                           result: result.map { ToolResult(toolUseID: "k", content: $0, isError: false, truncated: false) },
                           children: [])))
    }

    @Test func everyKindIsPositive() {
        let result = TurnResult(isError: false, subtype: "success", text: nil, durationMs: nil, costUSD: nil)
        let items: [TranscriptItem] = [
            .loadEarlier, .bottom, text(""), text("hello"),
            .row(.prompt(UserMessage(id: "p", text: "hi", parentToolUseID: nil))),
            .row(.thinking(id: "th", text: "hmm", isStreaming: false)),
            tool("Bash", result: "ok"), tool("Task"),
            .row(.turn(id: "u", result, limit: nil)),
            .row(.exit(id: "e", ProcessExit(status: 1, signaled: false, message: "boom\nline"))),
            .row(.exit(id: "e2", ProcessExit(status: 0, signaled: false, message: nil))),
            .row(.agentExit(AgentExit(reason: .crashed, message: nil, at: .now))),
            .row(.notice(id: "n", .object(["a": .number(1)])))
        ]
        for item in items {
            #expect(estimate(item) > 0)
            #expect(estimate(item, 0) > 0)
            #expect(estimate(item, -50) > 0)
        }
    }

    @Test func narrowerWidthIsTallerForText() {
        let body = String(repeating: "word ", count: 200)
        #expect(estimate(text(body), 300) > estimate(text(body), 900))
    }

    @Test func monotonicInTextLength() {
        var previous = 0.0
        for count in [1, 20, 100, 400, 1600] {
            let height = estimate(text(String(repeating: "a", count: count)))
            #expect(height >= previous)
            previous = height
        }
    }

    @Test func largeTableIsTallerThanSmall() {
        func table(_ rows: Int) -> String {
            (["| a | b |", "|---|---|"] + (0..<rows).map { "| \($0) | x |" }).joined(separator: "\n")
        }
        #expect(estimate(text(table(40))) > estimate(text(table(5))))
    }

    @Test func fencedCodeCountsItsLines() {
        func code(_ lines: Int) -> String {
            "```\n" + (0..<lines).map { "line \($0)" }.joined(separator: "\n") + "\n```"
        }
        #expect(estimate(text(code(30))) > estimate(text(code(3))))
    }

    @Test func paragraphsAddUp() {
        #expect(estimate(text("one\n\ntwo\n\nthree")) > estimate(text("one")))
    }

    @Test func collapsedToolAndTurnAreConstant() {
        #expect(estimate(tool("Bash", result: "a")) == estimate(tool("Bash", result: String(repeating: "a\n", count: 500))))
        #expect(estimate(tool("Bash"), 300) == estimate(tool("Bash"), 1200))
    }

    @Test func expandedByDefaultToolIsTallerThanCollapsed() {
        let edit: JSONValue = .object([
            "file_path": .string("/a.swift"),
            "old_string": .string("a\nb"),
            "new_string": .string("a\nb\nc\nd")
        ])
        let item = tool("Edit", input: edit)
        guard case .row(.tool(let row)) = item else { Issue.record("not a tool row"); return }
        #expect(ToolSummary(row).expandsByDefault)
        #expect(estimate(item) > estimate(tool("Bash")))
    }

    @Test func tinyWidthDoesNotBlowUp() {
        let height = estimate(text(String(repeating: "a", count: 10_000)), 1)
        #expect(height.isFinite)
        #expect(height > 0)
    }

    @Test func nonFiniteWidthFallsBackToADefault() {
        let body = text(String(repeating: "word ", count: 100))
        for width in [Double.nan, .infinity, -.infinity] {
            let height = estimate(body, width)
            #expect(height.isFinite)
            #expect(height > 0)
        }
        #expect(estimate(body, .nan) == estimate(body, RowHeightEstimator.defaultWidth))
    }

    @Test func topLevelMessagesIncludeTheActionStrip() {
        let prompt = TranscriptItem.row(.prompt(UserMessage(id: "p", text: "hi", parentToolUseID: nil)))
        #expect(estimate(prompt) == RowHeightEstimator.rowInsets + RowHeightEstimator.promptPadding
            + RowHeightEstimator.markdown("hi", width: 700 - RowHeightEstimator.horizontalPadding - 24) + MessageActions.stripHeight)
        #expect(estimate(text("hello")) == RowHeightEstimator.rowInsets
            + RowHeightEstimator.markdown("hello", width: 700 - RowHeightEstimator.horizontalPadding) + MessageActions.stripHeight)
        let thinking = TranscriptItem.row(.thinking(id: "th", text: "hmm", isStreaming: false))
        #expect(estimate(thinking) == RowHeightEstimator.thinkingLineHeight)
    }
}
