import Foundation
@testable import Slots
import Testing

/// A `WatchdogState` behind a reference, so mutating calls can sit inside `#expect`.
final class Tracked {
    var state: WatchdogState

    init(maxRun: Duration?, maxIdle: Duration?, start: Double) { state = WatchdogState(maxRun: maxRun, maxIdle: maxIdle, start: start) }

    var lastActivity: Double { state.lastActivity }
    @discardableResult
    func record(_ sample: ActivitySample, at now: Double) -> Bool { state.record(sample, at: now) }
    func verdict(at now: Double) -> WatchdogVerdict? { state.verdict(at: now) }
    func nextWake(after now: Double, sampleInterval: Double) -> Double? { state.nextWake(after: now, sampleInterval: sampleInterval) }
    func publication(at now: Double) -> Double? { state.publication(at: now) }
    func suspend(at now: Double) { state.suspend(at: now) }
    func resume(at now: Double) { state.resume(at: now) }
}

/// Pure watchdog decisions (`WatchdogState`), hang report text (`HangReport`), env knobs (`WatchdogEnvironment`).
@Suite(.timeLimit(.minutes(1))) struct WatchdogTests {
    func sample(_ cpu: [Int32: UInt64], output: [Int64] = [0]) -> ActivitySample { ActivitySample(cpu: cpu, output: output) }

    @Test func zeroLimitsDisable() {
        let off = WatchdogState(maxRun: .zero, maxIdle: .zero, start: 0)
        #expect(off.isDisabled && !off.samplesActivity)
        #expect(off.verdict(at: 1e9) == nil)
        #expect(off.nextWake(after: 0, sampleInterval: 5) == nil)
        #expect(WatchdogState(maxRun: nil, maxIdle: nil, start: 0).isDisabled)
        let runOnly = WatchdogState(maxRun: .seconds(60), maxIdle: .zero, start: 10)
        #expect(!runOnly.isDisabled && !runOnly.samplesActivity)
        #expect(runOnly.nextWake(after: 20, sampleInterval: 5) == 70, "no sampling: only the deadline")
    }

    @Test func runCapFiresAtDeadline() {
        let state = WatchdogState(maxRun: .seconds(60), maxIdle: .seconds(600), start: 100)
        #expect(state.verdict(at: 159.9) == nil)
        #expect(state.verdict(at: 160) == .exceededMaxRun(.seconds(60)))
        #expect(state.nextWake(after: 158, sampleInterval: 5) == 160)
        #expect(state.nextWake(after: 100, sampleInterval: 5) == 105)
    }

    @Test func idleFiresWithoutActivity() {
        let state = Tracked(maxRun: nil, maxIdle: .seconds(2), start: 0)
        let still = sample([10: 5_000_000])
        #expect(!state.record(still, at: 0.5), "first sample is the baseline")
        #expect(!state.record(still, at: 1))
        #expect(state.verdict(at: 1.9) == nil)
        #expect(state.verdict(at: 2) == .idle(.seconds(2)))
    }

    @Test func outputChangeIsActivity() {
        let state = Tracked(maxRun: nil, maxIdle: .seconds(2), start: 0)
        state.record(sample([1: 0], output: [7]), at: 1)
        #expect(state.record(sample([1: 0], output: [8]), at: 1.5))
        #expect(state.lastActivity == 1.5)
        #expect(state.verdict(at: 3) == nil)
        #expect(state.verdict(at: 3.5) == .idle(.seconds(2)))
    }

    @Test func pidSetChangeIsActivity() {
        let state = Tracked(maxRun: nil, maxIdle: .seconds(2), start: 0)
        state.record(sample([1: 100]), at: 1)
        #expect(state.record(sample([1: 100, 2: 0]), at: 2))
        #expect(state.record(sample([1: 100]), at: 3), "a process exiting is a change too")
        #expect(!state.record(sample([1: 100]), at: 4))
    }

    @Test func cpuGrowthCountsOnlyAboveShareOfWallTime() {
        let state = Tracked(maxRun: nil, maxIdle: .seconds(10), start: 0)
        state.record(sample([1: 0, 2: 0]), at: 0)
        // 5 s wall: 5 % = 250 ms. 240 ms spread over two processes is background noise, not progress.
        #expect(!state.record(sample([1: 120_000_000, 2: 120_000_000]), at: 5))
        #expect(state.record(sample([1: 250_000_000, 2: 240_000_000]), at: 10), "250 ms in 5 s")
        // A busy process keeps it alive.
        #expect(state.record(sample([1: 5_000_000_000, 2: 40_000_000]), at: 15))
        #expect(state.lastActivity == 15)
    }

    /// A hung test tree (blocked in `waitpid`, ~30 idle children, runtime threads) still burns 1–1.5 % of wall time with
    /// no output and no pid churn (#470): that background level is not progress.
    @Test func steadyBackgroundCPUIsIdle() {
        let state = Tracked(maxRun: nil, maxIdle: .seconds(60), start: 0)
        var cpu: UInt64 = 0
        state.record(sample([1: cpu, 2: 0]), at: 0)
        for tick in 1...12 {
            cpu += tick.isMultiple(of: 2) ? 75_000_000 : 50_000_000 // 1–1.5 % of each 5 s
            #expect(!state.record(sample([1: cpu, 2: 0]), at: Double(tick) * 5))
        }
        #expect(state.verdict(at: 60) == .idle(.seconds(60)))
    }

    @Test func cpuOfExitedProcessIgnored() {
        let state = Tracked(maxRun: nil, maxIdle: .seconds(10), start: 0)
        state.record(sample([1: 9_000_000_000, 2: 0]), at: 0)
        // 2 vanished (pid change = activity); with the same pids again, a lower total is no activity.
        #expect(state.record(sample([1: 9_000_000_000]), at: 5))
        #expect(!state.record(sample([1: 9_000_000_000]), at: 10))
    }

    @Test func publicationOnlyOnNewActivityAndRateLimited() {
        let state = Tracked(maxRun: nil, maxIdle: .seconds(60), start: 0)
        state.record(sample([1: 0], output: [0]), at: 0)
        #expect(state.publication(at: 1) == nil, "nothing happened yet")
        state.record(sample([1: 0], output: [1]), at: 2)
        #expect(state.publication(at: 2) == 2)
        state.record(sample([1: 0], output: [2]), at: 3)
        #expect(state.publication(at: 3) == nil, "within 5 s of the last touch")
        #expect(state.publication(at: 7) == 3)
        #expect(state.publication(at: 20) == nil, "no new activity")
        state.record(sample([1: 0], output: [3]), at: 21)
        #expect(state.publication(at: 21) == 21)
    }

    @Test func suspendStopsClocksAndResumeShiftsDeadlines() {
        let state = Tracked(maxRun: .seconds(10), maxIdle: .seconds(4), start: 0)
        state.record(sample([1: 0]), at: 1)
        state.suspend(at: 2)
        #expect(state.verdict(at: 100) == nil, "stopped by job control: no kill")
        #expect(state.nextWake(after: 100, sampleInterval: 1) == nil)
        #expect(!state.record(sample([1: 0]), at: 50))
        state.resume(at: 102)
        // 100 s stopped: run deadline 10 → 110; idle restarts at 102.
        #expect(state.verdict(at: 105) == nil)
        #expect(state.verdict(at: 106) == .idle(.seconds(4)))
        let busy = Tracked(maxRun: .seconds(10), maxIdle: nil, start: 0)
        busy.suspend(at: 5)
        busy.resume(at: 25)
        #expect(busy.verdict(at: 29.9) == nil)
        #expect(busy.verdict(at: 30) == .exceededMaxRun(.seconds(10)))
        #expect(!state.record(sample([1: 0]), at: 103), "baseline re-taken after resume")
    }

    @Test func verdictMessages() {
        #expect(WatchdogVerdict.exceededMaxRun(.seconds(3600)).message == "xcslot: exceeded max run 60m, killed")
        #expect(WatchdogVerdict.idle(.seconds(600)).message == "xcslot: idle for 10m (no output, no CPU), killed")
        #expect(WatchdogVerdict.idle(.seconds(2)).message == "xcslot: idle for 2s (no output, no CPU), killed")
        #expect(WatchdogVerdict.exceededMaxRun(.seconds(90)).treeHeading(pool: "xcode", seq: 7)
            == "xcslot: xcode:7 exceeded max run 1m30s; process tree before the kill:")
        #expect(WatchdogVerdict.idle(.seconds(600)).reason == "idle for 10m (no output, no CPU)")
        // The 124 line is the reason plus ", killed".
        for verdict in [WatchdogVerdict.idle(.seconds(5)), .exceededMaxRun(.seconds(7200))] {
            #expect(verdict.message == "xcslot: \(verdict.reason), killed")
        }
    }

    // MARK: - Hang report

    let tree = [
        TreeProcess(pid: 100, ppid: 1, name: "sh", arguments: "sh -c x", cpuNanoseconds: 1_500_000_000),
        TreeProcess(pid: 102, ppid: 100, name: "perl", arguments: "perl -e y", cpuNanoseconds: 0),
        TreeProcess(pid: 101, ppid: 100, name: "xcodebuild", arguments: "xcodebuild test", cpuNanoseconds: 2_000_000_000),
        TreeProcess(pid: 103, ppid: 101, name: "xctest", arguments: "", cpuNanoseconds: 10_000_000),
        TreeProcess(pid: 200, ppid: 1, name: "orphan", arguments: "orphan", cpuNanoseconds: 0),
    ]

    @Test func treeLinesIndentChildrenUnderParents() {
        #expect(HangReport.treeLines(tree) == [
            "  100 ppid 1 cpu 1.50s sh: sh -c x",
            "    101 ppid 100 cpu 2.00s xcodebuild: xcodebuild test",
            "      103 ppid 101 cpu 0.01s xctest",
            "    102 ppid 100 cpu 0.00s perl: perl -e y",
            "  200 ppid 1 cpu 0.00s orphan: orphan",
        ])
    }

    @Test func treeLinesSurviveParentCycle() {
        let cycle = [
            TreeProcess(pid: 1, ppid: 2, name: "a", arguments: "", cpuNanoseconds: 0),
            TreeProcess(pid: 2, ppid: 1, name: "b", arguments: "", cpuNanoseconds: 0),
        ]
        #expect(HangReport.treeLines(cycle).count == 2)
        #expect(HangReport.sampleOrder(cycle).count == 2)
    }

    @Test func sampleOrderIsLeafFirstAndCapped() {
        #expect(HangReport.sampleOrder(tree) == [103, 102, 200, 101, 100])
        #expect(HangReport.sampleOrder(tree, limit: 2) == [103, 102])
        let wide = (1...20).map { TreeProcess(pid: Int32(1000 + $0), ppid: 1000, name: "w", arguments: "", cpuNanoseconds: 0) }
            + [TreeProcess(pid: 1000, ppid: 1, name: "root", arguments: "", cpuNanoseconds: 0)]
        let order = HangReport.sampleOrder(wide)
        #expect(order.count == HangReport.maxSamples)
        #expect(!order.contains(1000))
    }

    /// A stall report samples the busy test process, not a fake's idle `sleep` leaves (#496).
    @Test func stallSampleOrderIsMostCPUFirstAndCapped() {
        #expect(HangReport.stallSampleOrder(tree) == [101, 100, 103, 102, 200])
        #expect(HangReport.stallSampleOrder(tree, limit: 1) == [101])
    }

    @Test func fileNameFormat() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)  // 2027-01-15 08:00:00 UTC
        let name = HangReport.fileName(pool: "xcode", seq: 42, pid: 777, date: date, timeZone: TimeZone(identifier: "UTC")!)
        #expect(name == "xcode-42-777-20270115-080000.txt")
        let stall = HangReport.stallFileName(pool: "xcode", seq: 42, pid: 777, date: date, timeZone: TimeZone(identifier: "UTC")!)
        #expect(stall == "stall-xcode-42-777-20270115-080000.txt", "scripts/test.sh skips `stall-*` when naming a hang report")
    }

    @Test func headerHasReasonTicketAndTree() {
        let ticket = Ticket(
            seq: 3, pid: 55, pool: "vm", weight: 1, project: "p", worktree: "/w", label: "ui tests", command: "xcodebuild test",
            enqueuedAt: Date()
        )
        let text = HangReport.header(verdict: .idle(.seconds(600)), ticket: ticket, childPid: 100, date: Date(), tree: tree)
        #expect(text.contains("reason: xcslot: idle for 10m (no output, no CPU), killed"))
        #expect(text.contains("ticket: vm:3 (xcslot pid 55, child pid 100)"))
        #expect(text.contains("label: ui tests"))
        #expect(text.contains("    101 ppid 100 cpu 2.00s xcodebuild: xcodebuild test\n"))
        #expect(HangReport.sampleSection(pid: 5, name: "x", output: nil).contains("no sample"))
        #expect(HangReport.sampleSection(pid: 5, name: "x", output: "stack\n") == "\n== sample 5 (x) ==\nstack\n")
    }

    // MARK: - Environment

    @Test func environmentKnobs() {
        #expect(WatchdogEnvironment.sampleInterval([:]) == 5)
        #expect(WatchdogEnvironment.sampleInterval(["XCSLOT_ACTIVITY_INTERVAL": "0.2"]) == 0.2)
        #expect(WatchdogEnvironment.sampleInterval(["XCSLOT_ACTIVITY_INTERVAL": "0"]) == 5)
        #expect(WatchdogEnvironment.sampleInterval(["XCSLOT_ACTIVITY_INTERVAL": "-1"]) == 5)
        #expect(WatchdogEnvironment.sampleInterval(["XCSLOT_ACTIVITY_INTERVAL": "soon"]) == 5)
        #expect(WatchdogEnvironment.killGrace([:]) == 5)
        #expect(WatchdogEnvironment.killGrace(["XCSLOT_KILL_GRACE": "1"]) == 1)
        #expect(WatchdogEnvironment.killGrace(["XCSLOT_KILL_GRACE": "0"]) == 0)
        #expect(WatchdogEnvironment.killGrace(["XCSLOT_KILL_GRACE": "inf"]) == 5)
        #expect(WatchdogEnvironment.reapGrace([:]) == SlotStore.overdueGrace)
        #expect(WatchdogEnvironment.reapGrace(["XCSLOT_REAP_GRACE": "2"]) == 2)
        #expect(WatchdogEnvironment.sampleTool([:]) == "/usr/bin/sample")
        #expect(WatchdogEnvironment.sampleTool(["XCSLOT_SAMPLE": "/tmp/fake"]) == "/tmp/fake")
        #expect(WatchdogEnvironment.sampleTool(["XCSLOT_SAMPLE": ""]) == "/usr/bin/sample")
    }
}
