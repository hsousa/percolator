import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1101: a job the daemon matched to its call (`SlotJob.toolUseID`) goes on that call, wherever it sits and whether it
/// still runs; without the field the newest running command call takes it (#1100).
@MainActor @Suite(.timeLimit(.minutes(1))) struct ToolJobExactMatchTests {
    typealias C = TodoCardInsertionTests
    typealias T = ToolJobInsertionTests

    static func job(on toolUseID: String?) -> ToolJob {
        ToolJob(line: "swift test PercolatorUI \u{B7} 4m", status: nil, isWaiting: false, toolUseID: toolUseID)
    }

    static func subagent(_ id: String, children: [TranscriptRow]) -> ToolRow {
        ToolRow(id: id, name: "Task", input: .object([:]), result: nil, children: children)
    }

    @Test func aSlotsToolCallRidesIntoItsJob() {
        var slot = ToolJobInsertionTests.waitingSlot
        slot.job.toolUseID = "toolu_A"
        #expect(ToolJob(slot, now: SlotPresentationTests.now).toolUseID == "toolu_A")
        #expect(ToolJob(ToolJobInsertionTests.waitingSlot, now: SlotPresentationTests.now).toolUseID == nil)
    }

    @Test func aJobOutsideEveryAgentRidesNoCall() {
        // #1110: the person's `scripts/test.sh` in the session's terminal while the agent's `git status` runs.
        var slot = ToolJobInsertionTests.waitingSlot
        slot.job.outsideAgents = true
        let job = ToolJob(slot, now: SlotPresentationTests.now)
        #expect(job.outsideAgents)
        let rows: [TranscriptRow] = [C.prompt("u0"), .tool(T.tool("git"))]
        #expect(ToolJobInsertion.rows(rows, job: job, isTurnActive: true) == rows)
        let insertion = ToolJobInsertion()
        #expect(Array(insertion.rows(TranscriptRows(rows), job: job, isTurnActive: true)) == rows)
    }

    @Test func anUnmarkedJobStillFallsBack() {
        // An absent field (older daemon, Codex, an unmatched agent job) keeps the #1100 fallback.
        let job = ToolJob(ToolJobInsertionTests.waitingSlot, now: SlotPresentationTests.now)
        #expect(!job.outsideAgents)
        let rows: [TranscriptRow] = [C.prompt("u0"), .tool(T.tool("git"))]
        #expect(ToolJobInsertion.rows(rows, job: job, isTurnActive: true)[1] == .tool(T.tool("git").withJob(job)))
    }

    @Test func theMatchedCallWinsOverTheNewestRunningOne() {
        // Two calls at once: the older holds the slot.
        let rows: [TranscriptRow] = [C.prompt("u0"), .tool(T.tool("a")), .tool(T.tool("b"))]
        let job = Self.job(on: "a")
        #expect(ToolJobRules.target(in: rows, toolUseID: "a")?.toolID == "a")
        let out = ToolJobInsertion.rows(rows, job: job, isTurnActive: true)
        #expect(out == [C.prompt("u0"), .tool(T.tool("a").withJob(job)), .tool(T.tool("b"))])
    }

    @Test func withoutTheFieldTheNewestRunningCommandFallsBack() {
        let rows: [TranscriptRow] = [C.prompt("u0"), .tool(T.tool("a")), .tool(T.tool("b"))]
        let job = Self.job(on: nil)
        #expect(ToolJobInsertion.rows(rows, job: job, isTurnActive: true)[2] == .tool(T.tool("b").withJob(job)))
    }

    @Test func aBackgroundCallThatReturnedKeepsTheJobInALaterRowsTurn() {
        // The backgrounded call has its result; the agent waits in a Monitor; even past the turn's end the job is its.
        let rows: [TranscriptRow] = [
            C.prompt("u0"), .tool(T.tool("bg", done: true)), .tool(T.tool("m", "Monitor")), T.end, C.prompt("u1"),
        ]
        let job = Self.job(on: "bg")
        let out = ToolJobInsertion.rows(rows, job: job, isTurnActive: false)
        #expect(out[1] == .tool(T.tool("bg", done: true).withJob(job)))
        #expect(out.enumerated().allSatisfy { $0.offset == 1 || $0.element == rows[$0.offset] })
    }

    @Test func aSubagentsCallPutsItsJobOnTheSubagentRow() {
        // On the subagent's header, outside its fold (closed by default), never hidden among its rows.
        let inner = T.tool("inner")
        let subagent = Self.subagent("task", children: [C.reply("r"), .tool(inner)])
        let rows: [TranscriptRow] = [C.prompt("u0"), .tool(subagent), .tool(T.tool("b"))]
        let job = Self.job(on: "inner")
        #expect(ToolJobRules.target(in: rows, toolUseID: "inner").map { [String($0.index), $0.toolID] } == ["1", "task"])
        let out = ToolJobInsertion.rows(rows, job: job, isTurnActive: true)
        #expect(out[1] == .tool(subagent.withJob(job)))
        #expect(out[2] == rows[2], "the newest running call keeps no job")
    }

    @Test func aGroupMemberMatchedAfterItEndedIsTheGroupsLiveMember() {
        let group = ToolGroup(tools: [T.tool("bg", done: true), T.tool("r", "Read", done: true)])
        let job = Self.job(on: "bg")
        let out = ToolJobInsertion.rows([C.prompt("u0"), .toolGroup(group)], job: job, isTurnActive: true)
        guard case .toolGroup(let placed) = out[1] else { Issue.record("expected the group"); return }
        #expect(ToolJobRules.liveMember(of: placed)?.id == "bg")
    }

    @Test func aRunningGroupMemberStaysLiveOverAnEndedOneWithTheJob() {
        let group = ToolGroup(tools: [T.tool("bg", done: true).withJob(Self.job(on: "bg")), T.tool("log")])
        #expect(ToolJobRules.liveMember(of: group)?.id == "log")
        let running = ToolGroup(tools: [T.tool("a").withJob(Self.job(on: "a")), T.tool("log")])
        #expect(ToolJobRules.liveMember(of: running)?.id == "a")
    }

    @Test func aMatchedCallNotInTheRowsPlacesNothing() {
        // Another agent's call, or one older than the window: no line, never the fallback's.
        let rows: [TranscriptRow] = [C.prompt("u0"), .tool(T.tool("a"))]
        #expect(ToolJobRules.target(in: rows, toolUseID: "elsewhere") == nil)
        #expect(ToolJobInsertion.rows(rows, job: Self.job(on: "elsewhere"), isTurnActive: true) == rows)
    }

    @Test func theIncrementalInsertionMovesTheJobToItsCall() {
        // The surface's insertion agrees with the reference, and its hint names the rows it touched.
        let insertion = ToolJobInsertion()
        let rows: [TranscriptRow] = [C.prompt("u0"), .tool(T.tool("a")), .tool(T.tool("b"))]
        let base = C.base(rows, generation: 9_410_001, changes: nil)
        let first = insertion.rows(base, job: Self.job(on: nil), isTurnActive: true)
        #expect(Array(first) == ToolJobInsertion.rows(rows, job: Self.job(on: nil), isTurnActive: true))
        let second = insertion.rows(base, job: Self.job(on: "a"), isTurnActive: true)
        #expect(Array(second) == ToolJobInsertion.rows(rows, job: Self.job(on: "a"), isTurnActive: true))
        #expect(second.changes == TranscriptRowChanges(previous: first.generation, stablePrefix: 3, changed: [1, 2]))
        // The turn ends with the job still on its (now finished) call: it stays.
        let ended = insertion.rows(base, job: Self.job(on: "a"), isTurnActive: false)
        #expect(Array(ended) == Array(second))
    }
}
