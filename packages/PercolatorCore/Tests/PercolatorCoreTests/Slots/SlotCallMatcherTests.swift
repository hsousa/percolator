import Foundation
@testable import PercolatorCore
import Testing

/// Job -> tool call (#1101): the job's ancestor right under an agent's process is the call's shell, matched by start time
/// to the call the daemon saw just before it.
@Suite(.timeLimit(.minutes(1))) struct SlotCallMatcherTests {
    static let agent: Int32 = 100
    static let t0 = Date(timeIntervalSince1970: 1_000_000)

    static func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    /// The agent (100), its MCP server (101) and `shells` (pid -> start), each running `test.sh` (pid * 10) and the
    /// queued `swift` (pid * 100).
    static func tree(shells: [Int32: TimeInterval], extra: [Int32: (parent: Int32, name: String, start: TimeInterval)] = [:]) -> ProcessTree {
        var tree = ProcessTree(parent: [agent: 1, 101: agent])
        tree.started = [agent: at(-60), 101: at(-59)]
        for (shell, start) in shells {
            tree.parent[shell] = agent
            tree.started[shell] = at(start)
            tree.parent[shell * 10] = shell
            tree.parent[shell * 100] = shell * 10
        }
        for (pid, info) in extra {
            tree.parent[pid] = info.parent
            tree.started[pid] = at(info.start)
        }
        return tree
    }

    static func calls(_ calls: [(String, TimeInterval)]) -> AgentCommandCalls {
        AgentCommandCalls(processID: agent, calls: calls.map { CommandCall(toolUseID: $0.0, seenAt: at($0.1)) })
    }

    @Test func twoConcurrentCallsEachGetTheirOwnJob() {
        // A runs from 0 s, B from 30 s: the job holding the slot is A's, the queued one B's.
        let tree = Self.tree(shells: [200: 0.05, 300: 30.05])
        let ids = SlotCallMatcher.toolUseIDs(
            jobs: [("xcode:1", 20000), ("xcode:2", 30000)], agents: [Self.calls([("A", 0), ("B", 30)])], tree: tree)
        #expect(ids == ["xcode:1": "A", "xcode:2": "B"])
    }

    @Test func aBackgroundCallThatReturnedKeepsItsJob() {
        // A (backgrounded) returned; the agent went on to a Monitor (not a command) and a short Bash C that ended.
        let tree = Self.tree(shells: [200: 0.05])
        let ids = SlotCallMatcher.toolUseIDs(
            jobs: [("tests:4", 20000)], agents: [Self.calls([("A", 0), ("C", 40)])], tree: tree)
        #expect(ids == ["tests:4": "A"])
    }

    @Test func callsOfOneMessageGoInOrder() {
        // Two calls the daemon saw at the same instant: the older shell takes the older call.
        let tree = Self.tree(shells: [200: 0.1, 300: 0.2])
        let ids = SlotCallMatcher.toolUseIDs(
            jobs: [("xcode:1", 20000), ("xcode:2", 30000)], agents: [Self.calls([("A", 0), ("B", 0)])], tree: tree)
        #expect(ids == ["xcode:1": "A", "xcode:2": "B"])
    }

    // MARK: Calls of one message run in order (#1669)

    /// The job of the shell started at `shell`, among one message's `calls`.
    static func jobCall(shell: TimeInterval, _ calls: [CommandCall]) -> String? {
        SlotCallMatcher.toolUseIDs(jobs: [("xcode:1", 20000)], agents: [AgentCommandCalls(processID: agent, calls: calls)],
                                   tree: tree(shells: [200: shell]))["xcode:1"]
    }

    static func call(_ id: String, _ seen: TimeInterval, background: Bool = false, ended: TimeInterval? = nil) -> CommandCall {
        CommandCall(toolUseID: id, seenAt: at(seen), messageID: "m", isBackground: background, endedAt: ended.map(at))
    }

    @Test func aCallQueuedBehindTheRunningOneTakesNoJob() {
        // The benchmark's shell runs the job; the read, seen 0.8 s after it, waits its turn without a shell.
        #expect(Self.jobCall(shell: 0.1, [Self.call("bench", 0), Self.call("read", 0.8)]) == "bench")
        // Another message's older call is no candidate.
        let older = CommandCall(toolUseID: "old", seenAt: Self.at(-9), messageID: "m0")
        #expect(Self.jobCall(shell: 0.1, [older, Self.call("bench", 0), Self.call("read", 0.8)]) == "bench")
    }

    @Test func theNextCallTakesTheJobOnceTheOneBeforeItEnded() {
        // The first call's result was read just after the second's shell started.
        #expect(Self.jobCall(shell: 5, [Self.call("read", 0, ended: 5.2), Self.call("bench", 0.8)]) == "bench")
        // A background call returned at once: the next call's shell started after that.
        #expect(Self.jobCall(shell: 0.6, [Self.call("server", 0, background: true, ended: 0.3), Self.call("bench", 0.2)]) == "bench")
    }

    @Test func aBackgroundCallsOwnShellStillMatchesIt() {
        // Its result came just after its shell started, within the tolerance.
        #expect(Self.jobCall(shell: 0.1, [Self.call("bench", 0, background: true, ended: 0.2), Self.call("read", 0.3)]) == "bench")
    }

    @Test func theLogKeepsACallsFirstResult() {
        var log = CommandCallLog()
        log.record("a", message: "m", isBackground: true, at: Self.at(0))
        log.end("a", at: Self.at(1))
        log.end("a", at: Self.at(2))
        log.end("other", at: Self.at(2))
        #expect(log.calls == [Self.call("a", 0, background: true, ended: 1)])
    }

    @Test func aShellSlightlyAheadOfItsCallStillMatches() {
        // The block's line reached the daemon just after the CLI spawned the shell (within the tolerance).
        let tree = Self.tree(shells: [200: 9.6])
        let ids = SlotCallMatcher.toolUseIDs(jobs: [("xcode:1", 20000)], agents: [Self.calls([("A", 0), ("B", 10)])], tree: tree)
        #expect(ids == ["xcode:1": "B"])
    }

    @Test func aJobOutsideEveryAgentMapsToNone() {
        // A terminal's shell (400, under a login shell) and a job whose ancestry is unreadable.
        let tree = Self.tree(shells: [200: 0.05], extra: [400: (1, "zsh", 5), 4000: (400, "swift", 6)])
        let ids = SlotCallMatcher.toolUseIDs(
            jobs: [("xcode:1", 4000), ("xcode:2", 9999)], agents: [Self.calls([("A", 0)])], tree: tree)
        #expect(ids.isEmpty)
    }

    @Test func aTerminalsJobIsMarkedOutsideEveryAgent() {
        // #1110: a terminal's shell (400, a login shell under launchd) runs 4000; an agent's job (20000) and a job whose
        // chain is cut short (9999, gone) stay unmarked.
        let tree = Self.tree(shells: [200: 0.05], extra: [400: (1, "zsh", 5), 4000: (400, "swift", 6)])
        let jobs: [(id: String, pid: Int32)] = [("xcode:1", 4000), ("xcode:2", 20000), ("xcode:3", 9999)]
        #expect(SlotCallMatcher.outsideAgents(jobs: jobs, agents: [Self.calls([("A", 0)])], tree: tree) == ["xcode:1"])
    }

    @Test func anAgentsUnmatchedJobIsNotMarked() {
        // #1110: the agent streamed no command call yet (Codex, a call seen too late): its job is still an agent's.
        let tree = Self.tree(shells: [200: 0.05], extra: [400: (1, "zsh", 5), 4000: (400, "swift", 6)])
        let agents = [AgentCommandCalls(processID: Self.agent, calls: [])]
        let jobs: [(id: String, pid: Int32)] = [("xcode:1", 20000), ("xcode:2", 4000)]
        #expect(SlotCallMatcher.toolUseIDs(jobs: jobs, agents: agents, tree: tree).isEmpty)
        #expect(SlotCallMatcher.outsideAgents(jobs: jobs, agents: agents, tree: tree) == ["xcode:2"])
    }

    @Test func withoutALiveAgentNothingIsMarked() {
        // No agent process runs, so no call could take the job either way: no tree read is needed.
        let tree = Self.tree(shells: [:], extra: [400: (1, "zsh", 5), 4000: (400, "swift", 6)])
        #expect(SlotCallMatcher.outsideAgents(jobs: [("xcode:1", 4000)], agents: [], tree: tree).isEmpty)
    }

    @Test func aShellOlderThanEveryCallMapsToNone() {
        let tree = Self.tree(shells: [200: 0.05])
        let ids = SlotCallMatcher.toolUseIDs(jobs: [("xcode:1", 20000)], agents: [Self.calls([("A", 5)])], tree: tree)
        #expect(ids.isEmpty)
    }

    @Test func childrenRunningNoJobTakeNoCall() {
        // The CLI's own `rg` (a Grep call) started after B: B's shell still gets B.
        let tree = Self.tree(shells: [200: 30.05], extra: [500: (Self.agent, "rg", 31)])
        let ids = SlotCallMatcher.toolUseIDs(jobs: [("xcode:1", 20000)], agents: [Self.calls([("A", 0), ("B", 30)])], tree: tree)
        #expect(ids == ["xcode:1": "B"])
    }

    @Test func aHookOrStatusLineShellTakesNoCall() {
        // B (backgrounded) runs the job; a newer `sh -c` (a hook, the status line) runs nothing queued: B keeps its job.
        let tree = Self.tree(shells: [200: 30.05], extra: [500: (Self.agent, "sh", 45)])
        let ids = SlotCallMatcher.toolUseIDs(jobs: [("xcode:1", 20000)], agents: [Self.calls([("A", 0), ("B", 30)])], tree: tree)
        #expect(ids == ["xcode:1": "B"])
    }

    @Test func eachAgentMatchesOnlyItsOwnShells() {
        var tree = Self.tree(shells: [200: 0.05])
        tree.parent[600] = 1
        tree.parent[700] = 600
        tree.started[700] = Self.at(50.05)
        tree.parent[7000] = 700
        let other = AgentCommandCalls(processID: 600, calls: [CommandCall(toolUseID: "X", seenAt: Self.at(50))])
        let ids = SlotCallMatcher.toolUseIDs(
            jobs: [("xcode:1", 20000), ("xcode:2", 7000)], agents: [Self.calls([("A", 0)]), other], tree: tree)
        #expect(ids == ["xcode:1": "A", "xcode:2": "X"])
    }

    @Test func aShellWithoutAStartTimeIsSkipped() {
        var tree = Self.tree(shells: [200: 0.05])
        tree.started[200] = nil
        let ids = SlotCallMatcher.toolUseIDs(jobs: [("xcode:1", 20000)], agents: [Self.calls([("A", 0)])], tree: tree)
        #expect(ids.isEmpty)
    }

    @Test func theLogKeepsFirstStampsAndTheNewestCalls() {
        var log = CommandCallLog()
        log.record("a", at: Self.at(0))
        log.record("a", at: Self.at(5))
        #expect(log.calls == [CommandCall(toolUseID: "a", seenAt: Self.at(0))])
        for index in 1 ... CommandCallLog.maxCalls { log.record("c\(index)", at: Self.at(Double(index))) }
        #expect(log.calls.count == CommandCallLog.maxCalls)
        #expect(log.calls.first?.toolUseID == "c1")
        #expect(log.calls.last?.toolUseID == "c\(CommandCallLog.maxCalls)")
    }

    @Test func aShellThatExecdItsCommandStillCounts() {
        // `zsh -c swift build` may exec swift in place: the job's own pid is the agent's child.
        var tree = Self.tree(shells: [:])
        tree.parent[800] = Self.agent
        tree.started[800] = Self.at(0.05)
        let ids = SlotCallMatcher.toolUseIDs(jobs: [("xcode:1", 800)], agents: [Self.calls([("A", 0)])], tree: tree)
        #expect(ids == ["xcode:1": "A"])
    }

    @Test func theLiveTreeReadsStartTimes() throws {
        // This test process: a start time in the past.
        let tree = ProcessTree.live()
        let me = getpid()
        let started = try #require(tree.started[me])
        #expect(started <= Date() && started > Date(timeIntervalSince1970: 1_000_000_000))
    }
}
