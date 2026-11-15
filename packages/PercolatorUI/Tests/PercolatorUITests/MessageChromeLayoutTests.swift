#if os(macOS)
import AppKit
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The strip is reserved under top-level prompts and replies only (streaming included), measured the way the table
/// measures a cell, and never for a subagent's nested messages.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct MessageChromeLayoutTests {
    private static let width = 700.0

    /// A row as the table measures it: through `TranscriptCellContent`, which enables actions for its row.
    private func cellHeight(_ row: TranscriptRow, rowState: TranscriptRowState? = nil) throws -> Double {
        let content = TranscriptCellContent(
            item: .row(row), version: 0, isLoadingOlder: false, rowState: rowState, retry: nil, loadEarlier: {},
            openTask: nil, taskKeys: [:], messageActionContext: MessageActionContext(), report: nil
        )
        return try #require(TranscriptCell(rootView: content).fittingHeight(width: Self.width))
    }

    /// The same row content with actions off, measured the same way (cell insets and `fixedSize` included). A prompt
    /// is its bubble alone, since a row with actions off is a nested one, whose prompt is plain text.
    private func baselineHeight(_ row: TranscriptRow, rowState: TranscriptRowState? = nil) -> Double {
        let content: AnyView = if case .prompt(let message) = row {
            AnyView(PromptBlock(message: message))
        } else {
            AnyView(TranscriptRowView(row: row, retry: nil))
        }
        let view = content
            .environment(\.messageActionsEnabled, false)
            .environment(\.transcriptRowState, rowState)
            .padding(.horizontal, Spacing.xxl)
            .padding(.vertical, TranscriptRowInsets.vertical(for: .row(row)))
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = []
        return Double(controller.sizeThatFits(in: CGSize(width: Self.width, height: 0)).height)
    }

    private let prompt = TranscriptRow.prompt(UserMessage(id: "p", text: "hello", parentToolUseID: nil))
    private let reply = TranscriptRow.text(id: "m#0", text: "Hello from Claude.", isStreaming: false)
    private let streaming = TranscriptRow.text(id: "m#1", text: "Hello", isStreaming: true)

    @Test func topLevelMessagesReserveTheStrip() throws {
        for row in [prompt, reply, streaming] {
            let baseline = baselineHeight(row)
            // A streaming reply's reader gets its text on appear, which an offscreen measurement never does, so only its
            // insets show; the strip must still be reserved under it.
            if row != streaming { #expect(baseline > 20, "\(row.id): the content collapsed (\(baseline))") }
            #expect(abs(try cellHeight(row) - baseline - MessageActions.stripHeight) < 0.5, "\(row.id)")
        }
    }

    @Test func theSendTimeNeverChangesTheRowHeight() throws {
        let sent = Date(timeIntervalSince1970: 1_800_000_000)
        let timedReply = TranscriptRow.text(id: "m#0", text: "Hello from Claude.", isStreaming: false, sentAt: sent)
        let timedPrompt = TranscriptRow.prompt(UserMessage(id: "p", text: "hello", parentToolUseID: nil, sentAt: sent))
        #expect(abs(try cellHeight(timedReply) - cellHeight(reply)) < 0.5)
        #expect(abs(try cellHeight(timedPrompt) - cellHeight(prompt)) < 0.5)
    }

    @Test func aQueuedRowReservesTheStripUnderItsCaption() throws {
        let queued = TranscriptRow.queued(QueuedPrompt(id: "q", text: "hello", queuedAt: .now), paused: false)
        let baseline = baselineHeight(queued)
        // The caption line sits under the prompt's text.
        #expect(baseline > baselineHeight(prompt))
        #expect(abs(try cellHeight(queued) - baseline - MessageActions.stripHeight) < 0.5)
    }

    /// `RowHeightEstimator.queuedCaptionHeight` is what the caption really adds over the same prompt (the estimator only
    /// guesses before a row is measured, so a close value keeps the first layout of a queued row from jumping).
    @Test func theEstimatedQueuedCaptionMatchesTheRealOne() {
        let queued = TranscriptRow.queued(QueuedPrompt(id: "q", text: "hello", queuedAt: .now), paused: false)
        let measured = baselineHeight(queued) - baselineHeight(prompt)
        #expect(abs(measured - RowHeightEstimator.queuedCaptionHeight) <= 1, "the caption adds \(measured)")
    }

    @Test func pausingNeverChangesAQueuedRowsHeight() throws {
        let prompt = QueuedPrompt(id: "q", text: "hello", queuedAt: .now)
        #expect(abs(try cellHeight(.queued(prompt, paused: true)) - cellHeight(.queued(prompt, paused: false))) < 0.5)
    }

    @Test func theQueuedCaptionSaysWhetherTheQueueIsPaused() {
        #expect(QueuedPromptView.caption(paused: false) == "Queued")
        #expect(QueuedPromptView.caption(paused: true) == "Queued · paused")
    }

    @Test func otherRowsNeverGetTheStrip() throws {
        let thinking = TranscriptRow.thinking(id: "th", text: "hmm", isStreaming: false)
        #expect(abs(try cellHeight(thinking) - baselineHeight(thinking)) < 0.5)
    }

    /// One-liners measure as the estimator guesses them (#660): a first layout of a tool run never jumps.
    @Test func oneLinersMeasureAsEstimated() throws {
        let tool = TranscriptRow.tool(ToolRow(id: "b", name: "Bash", input: .object(["command": .string("ls")]),
                                              result: ToolResult(toolUseID: "b", content: "a\nb", isError: false, truncated: false),
                                              children: []))
        let thinking = TranscriptRow.thinking(id: "th", text: "hmm", isStreaming: false)
        let turn = TranscriptRow.turn(id: "u", TurnResult(isError: false, subtype: "success", text: nil, durationMs: 4200, costUSD: nil),
                                      limit: nil)
        for row in [tool, thinking, turn] {
            let estimate = RowHeightEstimator.height(for: .row(row), width: Self.width)
            let cell = try cellHeight(row)
            #expect(abs(cell - estimate) < 0.5, "\(row.id): cell \(cell), estimate \(estimate)")
        }
    }

    /// An answered question card (prose question and answer, #660) is estimated close to what it measures, never far over.
    @Test func anAnsweredCardMeasuresCloseToItsEstimate() throws {
        let cards: [[QuestionAnswer]] = [
            [QuestionAnswer(question: "Layout?", answer: "Stacked")],
            [QuestionAnswer(question: "Layout?", answer: "Stacked", notes: "keep it tight")],
            [QuestionAnswer(question: String(repeating: "Which layout reads best? ", count: 8), answer: "Stacked"),
             QuestionAnswer(question: "Color?", answer: "Blue")],
        ]
        for answers in cards {
            let row = TranscriptRow.tool(AnsweredQuestionsTests.row(answers: answers))
            let estimate = RowHeightEstimator.height(for: .row(row), width: Self.width)
            let cell = try cellHeight(row)
            #expect(estimate <= cell + 1 && cell - estimate <= 12, "\(answers.count) answers: cell \(cell), estimate \(estimate)")
        }
    }

    @Test func aSubagentsNestedMessagesGetNoStrip() throws {
        let nestedPrompt = TranscriptRow.prompt(UserMessage(id: "np", text: "do the thing", parentToolUseID: "task-1"))
        let nestedReply = TranscriptRow.text(id: "nm#0", text: "Done the thing.", isStreaming: false)
        let task = TranscriptRow.tool(ToolRow(
            id: "task-1", name: "Task", input: .object(["description": .string("Sub")]), result: nil,
            children: [nestedPrompt, nestedReply]
        ))
        let rowState = TranscriptRowState()
        // Expanded, so the nested rows render (`SubagentBlock`'s key: the tool id plus the subagent suffix).
        rowState.setExpanded("task-1" + TranscriptRowState.subagentSuffix, true)
        let baseline = baselineHeight(task, rowState: rowState)
        let collapsed = baselineHeight(task)
        #expect(baseline > collapsed, "the subagent block didn't expand, so the nested rows weren't measured")
        #expect(abs(try cellHeight(task, rowState: rowState) - baseline) < 0.5)
    }
}
#endif
