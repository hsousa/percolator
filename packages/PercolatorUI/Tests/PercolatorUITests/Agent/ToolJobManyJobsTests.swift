import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1140: the transcript gets every agent job of the session; each matched one rides its own call, so a running job no
/// longer hides another call's waiting one.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ToolJobManyJobsTests {
    typealias C = TodoCardInsertionTests
    typealias T = ToolJobInsertionTests
    typealias S = SlotPresentationTests

    static func job(_ id: String, state: SlotJobState, position: Int? = nil, on toolUseID: String?) -> SlotJob {
        var job = S.job(id, state: state, position: position, admittedAgo: state == .running ? 120 : nil)
        job.toolUseID = toolUseID
        return job
    }

    /// The session's jobs as the transcript reads them: a running one on `run`, a waiting one on `wait`.
    static func jobs(running run: String?, waiting wait: String?) -> [ToolJob] {
        let snapshot = SlotSnapshot(revision: 1, pools: [], jobs: [
            job("xcode:1", state: .running, on: run), job("xcode:2", state: .waiting, position: 1, on: wait),
        ])
        return SlotStatus.ofAgentJobs(S.mine, in: snapshot).map { ToolJob($0, now: S.now) }
    }

    @Test func twoAgentsEachShowTheirOwnJob() throws {
        let jobs = Self.jobs(running: "a1", waiting: "b1")
        let running = try #require(jobs.first { !$0.isWaiting })
        let waiting = try #require(jobs.first { $0.isWaiting })
        // Agent A's transcript: its running call.
        let a: [TranscriptRow] = [C.prompt("u0"), .tool(T.tool("a1"))]
        #expect(ToolJobInsertion.rows(a, jobs: jobs, isTurnActive: true) == [C.prompt("u0"), .tool(T.tool("a1").withJob(running))])
        // Agent B's: its waiting call, with its queue status.
        let b: [TranscriptRow] = [C.prompt("v0"), .tool(T.tool("b1"))]
        let out = ToolJobInsertion.rows(b, jobs: jobs, isTurnActive: true)
        #expect(out == [C.prompt("v0"), .tool(T.tool("b1").withJob(waiting))])
        #expect(waiting.status == "Queued \u{B7} 1st")
    }

    @Test func aBackgroundedRunningCallAndAForegroundWaitingCallBothShow() throws {
        let jobs = Self.jobs(running: "bg", waiting: "fg")
        let running = try #require(jobs.first { !$0.isWaiting })
        let waiting = try #require(jobs.first { $0.isWaiting })
        let rows: [TranscriptRow] = [C.prompt("u0"), .tool(T.tool("bg", done: true)), .tool(T.tool("fg"))]
        let out = ToolJobInsertion.rows(rows, jobs: jobs, isTurnActive: true)
        #expect(out == [C.prompt("u0"), .tool(T.tool("bg", done: true).withJob(running)), .tool(T.tool("fg").withJob(waiting))])
        // In a group too: both members.
        let group = ToolGroup(tools: [T.tool("bg", done: true), T.tool("fg")])
        let grouped = ToolJobInsertion.rows([C.prompt("u0"), .toolGroup(group)], jobs: jobs, isTurnActive: true)
        #expect(grouped[1] == .toolGroup(ToolGroup(tools: [T.tool("bg", done: true).withJob(running), T.tool("fg").withJob(waiting)])))
    }

    @Test func unmatchedJobsShareOneFallback() {
        // An older daemon or Codex: no ids; the first job (running) on the newest running command call, the rest nowhere.
        let jobs = Self.jobs(running: nil, waiting: nil)
        let rows: [TranscriptRow] = [C.prompt("u0"), .tool(T.tool("a")), .tool(T.tool("b"))]
        #expect(ToolJobInsertion.rows(rows, jobs: jobs, isTurnActive: true)
            == [C.prompt("u0"), .tool(T.tool("a")), .tool(T.tool("b").withJob(jobs[0]))])
    }

    @Test func theFallbackNeverTakesAMatchedJobsCall() {
        // The newest running call holds its own job: the unmatched one goes nowhere.
        let jobs = Self.jobs(running: "b", waiting: nil)
        let rows: [TranscriptRow] = [C.prompt("u0"), .tool(T.tool("a")), .tool(T.tool("b"))]
        #expect(ToolJobInsertion.rows(rows, jobs: jobs, isTurnActive: true)
            == [C.prompt("u0"), .tool(T.tool("a")), .tool(T.tool("b").withJob(jobs[0]))])
    }

    @Test func oneCallWithTwoJobsShowsTheWaitingOne() {
        let jobs = Self.jobs(running: "a", waiting: "a")
        let rows: [TranscriptRow] = [C.prompt("u0"), .tool(T.tool("a"))]
        #expect(jobs[1].isWaiting)
        #expect(ToolJobInsertion.rows(rows, jobs: jobs, isTurnActive: true) == [C.prompt("u0"), .tool(T.tool("a").withJob(jobs[1]))])
    }

    @Test func aTerminalsJobAmongThemRidesNoCall() {
        var terminal = ToolJob(line: "t", status: nil, isWaiting: false)
        terminal.outsideAgents = true
        let matched = ToolJobExactMatchTests.job(on: "a")
        let rows: [TranscriptRow] = [C.prompt("u0"), .tool(T.tool("a")), .tool(T.tool("b"))]
        #expect(ToolJobInsertion.rows(rows, jobs: [terminal, matched], isTurnActive: true)
            == [C.prompt("u0"), .tool(T.tool("a").withJob(matched)), .tool(T.tool("b"))])
    }

    /// Both jobs placed, one leaves, then the other: each output agrees with the reference and names the rows it touched.
    @Test func theIncrementalInsertionTracksEveryPlacedRow() {
        let insertion = ToolJobInsertion()
        let jobs = Self.jobs(running: "bg", waiting: "fg")
        let rows: [TranscriptRow] = [C.prompt("u0"), .tool(T.tool("bg", done: true)), .tool(T.tool("fg")), C.reply("r")]
        let base = C.base(rows, generation: 9_420_001, changes: nil)
        #expect(insertion.rows(base, jobs: [], isTurnActive: true).generation == base.generation)

        let both = insertion.rows(base, jobs: jobs, isTurnActive: true)
        #expect(Array(both) == ToolJobInsertion.rows(rows, jobs: jobs, isTurnActive: true))
        #expect(both.changes == TranscriptRowChanges(previous: 9_420_001, stablePrefix: 4, changed: [1, 2]))
        #expect(insertion.rows(base, jobs: jobs, isTurnActive: true).generation == both.generation)

        // The running job ends: its row goes back, the waiting one stays.
        let one = insertion.rows(base, jobs: [jobs[1]], isTurnActive: true)
        #expect(Array(one) == ToolJobInsertion.rows(rows, jobs: [jobs[1]], isTurnActive: true))
        #expect(one.changes == TranscriptRowChanges(previous: both.generation, stablePrefix: 4, changed: [1, 2]))

        let none = insertion.rows(base, jobs: [], isTurnActive: true)
        #expect(Array(none) == rows)
        #expect(none.changes == TranscriptRowChanges(previous: one.generation, stablePrefix: 4, changed: [2]))
    }
}

/// Review of #1140: where one line stands for several jobs (a subagent row, a closed group's band, the live slot), the
/// waiting one shows: a running job never hides a waiting one.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ToolJobWaitingFirstTests {
    typealias C = TodoCardInsertionTests
    typealias T = ToolJobInsertionTests
    typealias M = ToolJobManyJobsTests

    @Test func aSubagentRowShowsItsWaitingJob() throws {
        let jobs = M.jobs(running: "n1", waiting: "n2")
        let waiting = try #require(jobs.first { $0.isWaiting })
        let subagent = ToolJobExactMatchTests.subagent("task", children: [.tool(T.tool("n1")), .tool(T.tool("n2"))])
        let out = ToolJobInsertion.rows([C.prompt("u0"), .tool(subagent)], jobs: jobs, isTurnActive: true)
        #expect(out[1] == .tool(subagent.withJob(waiting)))
    }

    @Test func aGroupsBandAndLiveSlotNameTheWaitingMember() throws {
        let jobs = M.jobs(running: "a", waiting: "b")
        let running = try #require(jobs.first { !$0.isWaiting })
        let waiting = try #require(jobs.first { $0.isWaiting })
        // The waiting call first, the running one newest: the waiting one still takes the band.
        let group = ToolGroup(tools: [T.tool("b").withJob(waiting), T.tool("a").withJob(running)])
        #expect(ToolJobRules.liveMember(of: group)?.id == "b")
        #expect(group.liveCall?.id == "b")
        // Without a waiting job: the newest running one carrying a job, as before.
        let plain = ToolGroup(tools: [T.tool("a").withJob(running), T.tool("c")])
        #expect(ToolJobRules.liveMember(of: plain)?.id == "a")
    }
}
