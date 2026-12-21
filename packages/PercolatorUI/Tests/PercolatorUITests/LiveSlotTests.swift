import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1316: one line stays at the transcript end for the whole turn: the activity row, or the run of calls the
/// transcript ends in, drawn live (`TranscriptBuilder.liveRow`).
@Suite(.timeLimit(.minutes(1))) struct LiveSlotTests {
    typealias Builder = TranscriptBuilderTests
    static let started = TurnActivityTests.started
    static let running = TurnActivityTests.running

    static func use(_ id: String, _ name: String = "Bash") -> ContentBlock { TurnActivityTests.use(id, name) }
    static func result(_ id: String, error: Bool = false) -> ToolResult {
        ToolResult(toolUseID: id, content: "ok", isError: error, truncated: false)
    }
    static func conversation(_ blocks: [ContentBlock], done: [String] = []) -> Conversation {
        var conversation = Conversation(items: [Builder.user("u", "go"), Builder.assistant("m", blocks)])
        conversation.toolResults = Dictionary(uniqueKeysWithValues: done.map { ($0, result($0)) })
        return conversation
    }
    static func rows(_ conversation: Conversation, _ activity: AgentActivity = running) -> [TranscriptRow] {
        TranscriptBuilder.rows(from: conversation, activity: activity, showingActivity: true, groupingToolCalls: true)
    }
    static func slot(_ row: TranscriptRow?) -> ToolGroup? {
        guard case .toolGroup(let group)? = row, group.live != nil else { return nil }
        return group
    }

    @Test(arguments: [[String](), ["a"]])
    func aLoneCallIsTheSlotRunningOrDoneAndKeepsItsRowID(done: [String]) {
        let rows = Self.rows(Self.conversation([Self.use("a")], done: done))
        #expect(rows.map(\.id) == ["u", "a"])
        #expect(Self.slot(rows.last)?.liveCall?.id == "a")
    }

    /// #1508: the slot's clock is the running call's own (from its message's `sentAt`), not the turn's; with no call
    /// running (or no time known) it has none.
    @Test func theClockIsTheRunningCallsOwn() {
        let sent = Self.started.addingTimeInterval(600)
        var running = Conversation(items: [Builder.user("u", "go"),
                                           .assistant(AssistantMessage(id: "m", parentToolUseID: nil, blocks: [Self.use("a")], sentAt: sent))])
        #expect(Self.slot(Self.rows(running).last)?.live?.startedAt == sent)
        running.toolResults = ["a": Self.result("a")]
        #expect(Self.slot(Self.rows(running).last)?.live?.startedAt == nil)
        #expect(Self.slot(Self.rows(Self.conversation([Self.use("a")])).last)?.live?.startedAt == nil)
    }

    @Test func aRunIsTheSlotUnderTheIdItSettlesWith() {
        let conversation = Self.conversation([Self.use("a", "Read"), Self.use("b")], done: ["a"])
        let rows = Self.rows(conversation)
        #expect(rows.map(\.id) == ["u", "group-a"])
        #expect(Self.slot(rows.last)?.liveCall?.id == "b")
        #expect(Self.rows(conversation, AgentActivity()).map(\.id).contains("group-a"))
    }

    @Test func theSlotNamesTheNewestRunningCallElseTheNewest() {
        let blocks = [Self.use("a"), Self.use("b"), Self.use("c")]
        #expect(Self.slot(Self.rows(Self.conversation(blocks, done: ["c"])).last)?.liveCall?.id == "b")
        #expect(Self.slot(Self.rows(Self.conversation(blocks, done: ["a", "b", "c"])).last)?.liveCall?.id == "c")
    }

    @Test func replyTextSettlesTheRunAndTheActivityRowTakesOver() {
        let rows = Self.rows(Self.conversation([Self.use("a"), .text("so")], done: ["a"]))
        #expect(rows.map(\.id) == ["u", "a", "m#1", TurnActivity.rowID])
        #expect(Self.slot(rows[1]) == nil)
    }

    /// The activity line never leaves while the turn works, even with a call left running above reply text.
    @Test func aCallRunningAboveReplyTextKeepsTheActivityRow() {
        #expect(Self.rows(Self.conversation([Self.use("a"), .text("so")])).last?.id == TurnActivity.rowID)
    }

    @Test func aRunSettlesWhileWaitingOnThePersonOrIdle() {
        let conversation = Self.conversation([Self.use("a")])
        for activity in [AgentActivity(isTurnActive: true, isWaiting: true), AgentActivity()] {
            let rows = Self.rows(conversation, activity)
            #expect(!rows.contains { Self.slot($0) != nil })
            #expect(!rows.contains { $0.id == TurnActivity.rowID })
        }
    }

    @Test func theCompactingCardTakesTheSlot() {
        var conversation = Self.conversation([Self.use("a")], done: ["a"])
        conversation.compaction = CompactionActivity(active: true, startedAt: Self.started)
        let rows = Self.rows(conversation)
        #expect(rows.last?.id == TurnActivity.rowID)
        #expect(!rows.contains { Self.slot($0) != nil })
    }

    @Test func aSubagentCallIsNamedLikeAnyCall() {
        #expect(Self.slot(Self.rows(Self.conversation([Self.use("a", "Task")])).last)?.liveCall?.id == "a")
    }

    @Test func aFailedLatestCallStaysNamedAndCounted() {
        var conversation = Self.conversation([Self.use("a")])
        conversation.toolResults = ["a": Self.result("a", error: true)]
        let group = Self.slot(Self.rows(conversation).last)
        #expect(group?.liveCall?.id == "a")
        #expect(group?.failedCount == 1)
    }

    /// A thought the turn is streaming is the slot under its own id: no "Thinking…" line over "Percolating…".
    @Test func aStreamingThoughtIsTheSlotUnderItsId() {
        let rows = Self.rows(Self.conversation([.thinking("hm")]))
        #expect(rows.map(\.id) == ["u", "m#0"])
        #expect(Self.slot(rows.last)?.members == [.thought(id: "m#0", text: "hm", isStreaming: true)])
    }

    /// #1508: a settled thought alone has no row (the reply says it).
    @Test func aThoughtSettlesOnceTheTurnMovesOnOrEnds() {
        let replied = Self.rows(Self.conversation([.thinking("hm"), .text("so")]))
        #expect(replied.map(\.id) == ["u", "m#1", TurnActivity.rowID])
        #expect(!replied.contains { Self.slot($0) != nil })
        #expect(!Self.rows(Self.conversation([.thinking("hm")]), AgentActivity()).contains { Self.slot($0) != nil })
    }

    @Test func aQueuedPromptFollowsTheSlot() {
        var conversation = Self.conversation([Self.use("a")])
        conversation.queue = PromptQueue(items: [QueuedPrompt(id: "q", text: "next", queuedAt: Self.started)])
        #expect(Self.rows(conversation).map(\.id) == ["u", "a", "queued-q"])
    }

    /// A short turn has no footer row: its last run is still no part of a turn that woke without a prompt.
    @Test func aRunFromAnEndedTurnIsNeverTheSlot() {
        var conversation = Self.conversation([Self.use("a")], done: ["a"])
        conversation.items.append(.turnResult(TurnResult(isError: false, subtype: "success", text: nil, durationMs: 1_000, costUSD: nil)))
        let rows = Self.rows(conversation)
        #expect(!rows.contains { Self.slot($0) != nil })
        #expect(rows.map(\.id).contains("a"))
    }

    @Test func withoutTheActivityRowThereIsNoSlot() {
        let rows = TranscriptBuilder.rows(from: Self.conversation([Self.use("a")]), activity: Self.running, groupingToolCalls: true)
        #expect(rows.last.map { Self.slot($0) == nil } == true)
    }

    /// Marking the slot changes what the row draws: its version must follow, or the table keeps the old drawing.
    @Test func goingLiveChangesTheRowsVersion() throws {
        let conversation = Self.conversation([Self.use("a"), Self.use("b")], done: ["a", "b"])
        let live = try #require(Self.rows(conversation).last)
        let settled = try #require(Self.rows(conversation, AgentActivity()).last { $0.id == "group-a" })
        #expect(TranscriptItem.row(live).contentVersion != TranscriptItem.row(settled).contentVersion)
    }
}
