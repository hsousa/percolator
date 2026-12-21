import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1100: the session's slot job rides on the newest running command call of the turn in flight, standalone or a group's
/// member; nothing without a job, a running command or a running turn; the change hint stays true.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ToolJobInsertionTests {
    typealias C = TodoCardInsertionTests

    static let job = ToolJob(line: "swift test PercolatorUI \u{B7} 4m", status: nil, isWaiting: false)
    static let waiting = ToolJob(line: "build, 1st in xcode \u{B7} <1m", status: "Queued \u{B7} 1st", isWaiting: true)

    static let waitingSlot = SlotStatus(
        job: SlotPresentationTests.job("xcode:1", state: .waiting, position: 1),
        phase: .waiting(position: 1, behind: nil))

    @Test func aSlotStatusReadsAsItsJob() {
        let job = ToolJob(Self.waitingSlot, now: SlotPresentationTests.now)
        #expect(job == ToolJob(line: Self.waitingSlot.jobLineText(now: SlotPresentationTests.now), status: "Queued \u{B7} 1st",
                               isWaiting: true))
    }

    /// #1113: a terminal's running job outranks the agent's waiting one in the session's pick, never on the call.
    @Test func aWaitingAgentCallShowsItsStatusBesideATerminalsRunningJob() throws {
        var terminal = SlotPresentationTests.job("xcode:1", state: .running)
        terminal.outsideAgents = true
        let waiting = SlotPresentationTests.job("xcode:2", state: .waiting, position: 1)
        let snapshot = SlotSnapshot(revision: 1, pools: [], jobs: [terminal, waiting])
        let statuses = SlotStatus.ofAgentJobs(SlotPresentationTests.mine, in: snapshot)
        let status = try #require(statuses.first)
        #expect(statuses.count == 1)
        let job = ToolJob(status, now: SlotPresentationTests.now)
        let rows: [TranscriptRow] = [C.prompt("u0"), .tool(Self.tool("a"))]
        let out = ToolJobInsertion.rows(rows, job: job, isTurnActive: true)
        #expect(out == [C.prompt("u0"), .tool(Self.tool("a").withJob(job))])
        #expect(job.status == "Queued \u{B7} 1st")
    }

    static func tool(_ id: String, _ name: String = "Bash", done: Bool = false) -> ToolRow {
        ToolRow(id: id, name: name, input: .object([:]),
                result: done ? ToolResult(toolUseID: id, content: "ok", isError: false, truncated: false) : nil, children: [])
    }

    static let end = TranscriptRow.turn(
        id: "end", TurnResult(isError: false, subtype: "success", text: nil, durationMs: nil, costUSD: nil), at: nil)

    static func target(_ rows: [TranscriptRow]) -> String? { ToolJobRules.target(in: rows)?.toolID }

    // MARK: Which call

    @Test func theNewestRunningCommandCallGetsTheJob() {
        let rows: [TranscriptRow] = [C.prompt("u0"), .tool(Self.tool("a")), .tool(Self.tool("b")), .tool(Self.tool("r", "Read"))]
        #expect(Self.target(rows) == "b")
        let out = ToolJobInsertion.rows(rows, job: Self.job, isTurnActive: true)
        #expect(out == [C.prompt("u0"), .tool(Self.tool("a")), .tool(Self.tool("b").withJob(Self.job)), .tool(Self.tool("r", "Read"))])
    }

    @Test func aFinishedCommandIsPassedOverAndCodexCommandsCount() {
        #expect(Self.target([C.prompt("u0"), .tool(Self.tool("a", "commandExecution")), .tool(Self.tool("b", done: true))]) == "a")
        #expect(Self.target([C.prompt("u0"), .tool(Self.tool("a", done: true))]) == nil)
        #expect(Self.target([C.prompt("u0"), .tool(Self.tool("r", "Read")), .tool(Self.tool("t", "Task"))]) == nil)
    }

    @Test func onlyTheTurnInFlightCounts() {
        // A call an interrupted turn left without a result is not running.
        #expect(Self.target([C.prompt("u0"), .tool(Self.tool("old")), C.prompt("u1")]) == nil)
        #expect(Self.target([C.prompt("u0"), .tool(Self.tool("old")), Self.end, C.reply("r")]) == nil)
    }

    /// #1512: a message the turn read is inside it.
    @Test func aMessageIntoTheTurnKeepsTheCallsJob() {
        let mid = TranscriptRow.prompt(UserMessage(id: "mid", text: "how far?", parentToolUseID: nil, midTurn: true))
        #expect(Self.target([C.prompt("u0"), .tool(Self.tool("a")), mid]) == "a")
        let question = TranscriptRow.tool(Self.tool("q", AnsweredQuestions.toolName))
        #expect(PendingQuestionInsertion.hiddenIndices([C.prompt("u0"), question, mid], pending: [], isTurnActive: true) == [1])
    }

    @Test func rowsAfterTheTurnDoNotHideItsCall() {
        let rows: [TranscriptRow] = [
            C.prompt("u0"), .tool(Self.tool("a")), .activity(TurnActivity(status: .working, startedAt: nil)),
            .queued(QueuedPrompt(id: "q", text: "next", queuedAt: .distantPast), paused: false),
        ]
        #expect(Self.target(rows) == "a")
    }

    @Test func aGroupsNewestRunningCommandMemberGetsTheJob() {
        let group = ToolGroup(tools: [Self.tool("a"), Self.tool("b"), Self.tool("c", "Read"), Self.tool("d", done: true)])
        let rows: [TranscriptRow] = [C.prompt("u0"), .toolGroup(group)]
        #expect(ToolJobRules.target(in: rows)?.index == 1)
        #expect(Self.target(rows) == "b")
        let out = ToolJobInsertion.rows(rows, job: Self.job, isTurnActive: true)
        #expect(out[1] == .toolGroup(ToolGroup(tools: [
            Self.tool("a"), Self.tool("b").withJob(Self.job), Self.tool("c", "Read"), Self.tool("d", done: true),
        ])))
    }

    @Test func noJobNoRunningTurnOrNoCommandLeavesTheRows() {
        let rows: [TranscriptRow] = [C.prompt("u0"), .tool(Self.tool("a"))]
        #expect(ToolJobInsertion.rows(rows, job: nil, isTurnActive: true) == rows)
        #expect(ToolJobInsertion.rows(rows, job: Self.job, isTurnActive: false) == rows)
        let read: [TranscriptRow] = [C.prompt("u0"), .tool(Self.tool("r", "Read"))]
        #expect(ToolJobInsertion.rows(read, job: Self.job, isTurnActive: true) == read)
    }

    @Test func callsOlderThanTheWindowAreNotRescanned() {
        var rows: [TranscriptRow] = [C.prompt("u0"), .tool(Self.tool("old"))]
        for index in 0 ..< ToolJobRules.window { rows.append(C.reply("r\(index)")) }
        #expect(Self.target(rows) == nil)
    }

    // MARK: Output

    @Test func withoutAJobTheBaseIsHandedOutAsIs() {
        let base = C.base([C.prompt("u0"), .tool(Self.tool("a"))], generation: 9_300_001, changes: nil)
        let insertion = ToolJobInsertion()
        #expect(insertion.rows(base, job: nil, isTurnActive: true).generation == base.generation)
    }

    /// The job arrives, ticks, moves to a newer call, then leaves: each output names only the rows it touched.
    @Test func theOutputChangesOnlyTheCallsRowAndHoldsItsHint() {
        let insertion = ToolJobInsertion()
        let rows: [TranscriptRow] = [C.prompt("u0"), .tool(Self.tool("a")), C.reply("r0")]
        let base = C.base(rows, generation: 9_400_001, changes: nil)
        #expect(insertion.rows(base, job: nil, isTurnActive: true).generation == 9_400_001)

        let placed = insertion.rows(base, job: Self.job, isTurnActive: true)
        #expect(Array(placed) == ToolJobInsertion.rows(rows, job: Self.job, isTurnActive: true))
        #expect(placed.changes == TranscriptRowChanges(previous: 9_400_001, stablePrefix: 3, changed: [1]))
        // Nothing changed: the same output.
        #expect(insertion.rows(base, job: Self.job, isTurnActive: true).generation == placed.generation)

        // The job ticks: the call's row again.
        let ticked = insertion.rows(base, job: Self.waiting, isTurnActive: true)
        #expect(Array(ticked) == ToolJobInsertion.rows(rows, job: Self.waiting, isTurnActive: true))
        #expect(ticked.changes == TranscriptRowChanges(previous: placed.generation, stablePrefix: 3, changed: [1]))

        // A newer command starts: the line moves; both rows changed.
        let grown = rows + [.tool(Self.tool("b"))]
        let moved = insertion.rows(C.base(grown, generation: 9_400_002, changes: TranscriptRowChanges(previous: 9_400_001, stablePrefix: 3, changed: [])),
                                   job: Self.waiting, isTurnActive: true)
        #expect(Array(moved) == ToolJobInsertion.rows(grown, job: Self.waiting, isTurnActive: true))
        #expect(moved.changes == TranscriptRowChanges(previous: ticked.generation, stablePrefix: 3, changed: [1]))

        // The job ends: the line goes, the base comes back with a hint about the row it left.
        let base2 = C.base(grown, generation: 9_400_002, changes: nil)
        let gone = insertion.rows(base2, job: nil, isTurnActive: true)
        #expect(Array(gone) == grown)
        #expect(gone.changes == TranscriptRowChanges(previous: moved.generation, stablePrefix: 4, changed: [3]))
    }
}
