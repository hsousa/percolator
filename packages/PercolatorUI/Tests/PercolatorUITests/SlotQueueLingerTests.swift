import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// A just-finished job stays in the footer's list for `SlotQueueLinger.duration` with its exit, longer while its popover
/// is open; a cancelled (waiting) job and a disconnect never linger (#746).
@MainActor @Suite(.timeLimit(.minutes(1))) struct SlotQueueLingerTests {
    private typealias F = HostFixtures
    static let t0 = Date(timeIntervalSince1970: 1_000_000)

    /// What `slots.timelines` answers; nil = the request failed. Counts its calls. With `holdFirst` the first call
    /// doesn't return (whatever cancellation says, like a request in flight) until `releaseFirst()`, and then answers `[]`.
    @MainActor final class Runs {
        var answer: [SlotTimelineSummary]? = []
        var calls = 0
        var holdFirst = false
        private var released = false
        func releaseFirst() { released = true }
        func load() async -> [SlotTimelineSummary]? {
            calls += 1
            if holdFirst, calls == 1 {
                while !released { await Task.yield() }
                return []
            }
            return answer
        }
    }

    static func job(_ id: String, _ state: SlotJobState, pool: String = "xcode") -> SlotJob {
        SlotJob(
            id: id, pool: pool, weight: 1, state: state, project: "p", worktree: "/w", label: "build", command: "xcodebuild",
            enqueuedAt: t0, admittedAt: state == .running ? t0 : nil)
    }

    static func snapshot(_ jobs: [SlotJob], revision: UInt64 = 1) -> SlotSnapshot {
        SlotSnapshot(revision: revision, pools: [SlotPool(name: "xcode", budget: 2, used: 1)], jobs: jobs)
    }

    static func ended(_ id: String, exit: Int32?, started: Bool = true) -> SlotTimelineSummary {
        SlotTimelineSummary(jobID: id, pool: "xcode", startedAt: started ? t0 : nil, ended: true, exit: exit)
    }

    private func linger(_ clock: ManualClock, _ runs: Runs, now: Date = t0.addingTimeInterval(90)) -> SlotQueueLinger {
        SlotQueueLinger(clock: clock, now: { now }, runs: { await runs.load() })
    }

    private func ids(_ linger: SlotQueueLinger) -> [String] { linger.entries.map(\.id) }

    @Test func liveJobsAreListedInTheDaemonsOrder() {
        let linger = linger(ManualClock(), Runs())
        let jobs = [Self.job("vm:1", .running, pool: "vm"), Self.job("xcode:1", .running), Self.job("xcode:2", .waiting)]
        linger.update(Self.snapshot(jobs), isLive: true)
        #expect(ids(linger) == ["vm:1", "xcode:1", "xcode:2"])
        #expect(linger.entries.allSatisfy { $0.finish == nil })
        #expect(SlotQueueEntry.live(jobs).map(\.id) == ["vm:1", "xcode:1", "xcode:2"])
    }

    @Test func aFinishedRunningJobLingersWithItsExitThenGoesAfterThirtySeconds() async {
        let clock = ManualClock(), runs = Runs()
        let finishedAt = Self.t0.addingTimeInterval(90)
        let linger = linger(clock, runs, now: finishedAt)
        linger.update(Self.snapshot([Self.job("xcode:1", .running), Self.job("xcode:2", .waiting)]), isLive: true)
        runs.answer = [Self.ended("xcode:1", exit: 65)]
        linger.update(Self.snapshot([Self.job("xcode:2", .running)], revision: 2), isLive: true)

        #expect(ids(linger) == ["xcode:1", "xcode:2"], "the finished job keeps its place ahead of its pool's jobs")
        #expect(linger.entries.first?.finishedAt == finishedAt)
        #expect(await F.eventually { linger.entries.first?.finish == .exit(65) })
        #expect(runs.calls == 1)

        await clock.waitForSleepers(1)
        clock.advance(by: SlotQueueLinger.duration - .seconds(1))
        #expect(ids(linger) == ["xcode:1", "xcode:2"])
        clock.advance(by: .seconds(1))
        #expect(await F.eventually { self.ids(linger) == ["xcode:2"] })
    }

    @Test func aVanishedWaitingJobThatNeverStartedWasCancelledAndDoesNotLinger() async {
        let clock = ManualClock(), runs = Runs()
        let linger = linger(clock, runs)
        linger.update(Self.snapshot([Self.job("xcode:1", .running), Self.job("xcode:2", .waiting)]), isLive: true)
        runs.answer = [Self.ended("xcode:2", exit: nil, started: false)]
        linger.update(Self.snapshot([Self.job("xcode:1", .running)], revision: 2), isLive: true)
        #expect(await F.eventually { runs.calls == 1 })
        #expect(ids(linger) == ["xcode:1"])
        #expect(clock.sleeperCount == 0, "no timer and no retry for a cancelled job")
    }

    @Test func theFirstSnapshotAndTheFirstAfterADisconnectAreBaselines() async {
        let clock = ManualClock(), runs = Runs()
        let linger = linger(clock, runs)
        linger.update(Self.snapshot([Self.job("xcode:1", .running)]), isLive: true)
        linger.update(Self.snapshot([Self.job("xcode:2", .running)], revision: 2), isLive: true)
        #expect(ids(linger) == ["xcode:1", "xcode:2"])
        await clock.waitForSleepers(1)

        // Disconnected: the queue reads empty, which is not "everything finished"; what lingered goes with it.
        linger.update(.empty, isLive: false)
        #expect(linger.entries.isEmpty)
        #expect(await F.eventually { clock.sleeperCount == 0 }, "the linger's timer was cancelled")
        // Live again: the first snapshot is a new baseline, so a job missing from it never lingers.
        linger.update(Self.snapshot([]), isLive: true)
        #expect(linger.entries.isEmpty)
    }

    @Test func aPinnedJobOutlivesItsLingerUntilItsPopoverCloses() async {
        let clock = ManualClock(), runs = Runs()
        let linger = linger(clock, runs)
        linger.update(Self.snapshot([Self.job("xcode:1", .running)]), isLive: true)
        // The popover opened on the running job, which then finishes under it.
        linger.retain("xcode:1")
        linger.update(Self.snapshot([], revision: 2), isLive: true)
        await clock.waitForSleepers(1)
        clock.advance(by: SlotQueueLinger.duration)
        #expect(await F.eventually { linger.expired == ["xcode:1"] })
        #expect(ids(linger) == ["xcode:1"], "the job vanished under its open popover")

        // Its popover closes: the expired row goes with it.
        linger.release("xcode:1")
        #expect(linger.entries.isEmpty)
    }

    @Test func unpinningBeforeTheLingerEndsKeepsTheRowForItsFullTime() async {
        let clock = ManualClock(), runs = Runs()
        let linger = linger(clock, runs)
        linger.update(Self.snapshot([Self.job("xcode:1", .running)]), isLive: true)
        linger.retain("xcode:1")
        linger.update(Self.snapshot([], revision: 2), isLive: true)
        linger.release("xcode:1")
        #expect(ids(linger) == ["xcode:1"])
        await clock.waitForSleepers(1)
        clock.advance(by: SlotQueueLinger.duration)
        #expect(await F.eventually { linger.entries.isEmpty })
    }

    @Test func theExitIsAskedAgainWhileTheRunHasNotEndedThenLeftUnknown() async {
        let clock = ManualClock(), runs = Runs()
        let linger = linger(clock, runs)
        linger.update(Self.snapshot([Self.job("xcode:1", .running)]), isLive: true)
        // The timeline's writer may still be closing the run: listed but not ended, then not listed at all.
        runs.answer = [SlotTimelineSummary(jobID: "xcode:1", pool: "xcode", ended: false)]
        linger.update(Self.snapshot([], revision: 2), isLive: true)
        #expect(await F.eventually { runs.calls == 1 })
        // Two sleepers: the linger's timer and the lookup's retry.
        await clock.waitForSleepers(2)
        runs.answer = nil
        clock.advance(by: SlotQueueLinger.exitRetry)
        #expect(await F.eventually { runs.calls == 2 })
        await clock.waitForSleepers(2)
        clock.advance(by: SlotQueueLinger.exitRetry)
        #expect(await F.eventually { runs.calls == SlotQueueLinger.exitAttempts })
        #expect(linger.entries.first?.finish == .pending, "no exit known: the row says only that it finished")
        // Gave up: only the linger's timer still sleeps.
        #expect(await F.eventually { clock.sleeperCount == 1 })
    }

    @Test func aRunThatEndedWithoutAStatusReadsAsEndedWithoutRetrying() async {
        let clock = ManualClock(), runs = Runs()
        let linger = linger(clock, runs)
        linger.update(Self.snapshot([Self.job("xcode:1", .running)]), isLive: true)
        runs.answer = [Self.ended("xcode:1", exit: nil)]
        linger.update(Self.snapshot([], revision: 2), isLive: true)
        #expect(await F.eventually { linger.entries.first?.finish == .exit(nil) })
        #expect(await F.eventually { clock.sleeperCount == 1 })
        #expect(runs.calls == 1)
    }

    @Test func jobsFinishingWhileALookupRunsAreLookedUpToo() async {
        let clock = ManualClock(), runs = Runs()
        let linger = linger(clock, runs)
        linger.update(Self.snapshot([Self.job("xcode:1", .running), Self.job("xcode:2", .running)]), isLive: true)
        runs.answer = [SlotTimelineSummary(jobID: "xcode:1", pool: "xcode", ended: false)]
        linger.update(Self.snapshot([Self.job("xcode:2", .running)], revision: 2), isLive: true)
        #expect(await F.eventually { runs.calls == 1 })
        runs.answer = [Self.ended("xcode:2", exit: 0), Self.ended("xcode:1", exit: 1)]
        linger.update(Self.snapshot([], revision: 3), isLive: true)
        // Linger timers for both, plus the lookup's retry.
        await clock.waitForSleepers(3)
        clock.advance(by: SlotQueueLinger.exitRetry)
        #expect(await F.eventually { linger.entries.map(\.finish) == [.exit(1), .exit(0)] })
    }

    @Test func aLingeringJobOfAPoolWithNoLiveJobsGoesLast() {
        let linger = linger(ManualClock(), Runs())
        linger.update(Self.snapshot([Self.job("vm:1", .running, pool: "vm"), Self.job("xcode:1", .running)]), isLive: true)
        linger.update(Self.snapshot([Self.job("xcode:1", .running)], revision: 2), isLive: true)
        #expect(ids(linger) == ["xcode:1", "vm:1"])
    }

    @Test func aRowStaysWhileAnyWindowsPopoverHoldsIt() async {
        let clock = ManualClock(), runs = Runs()
        let linger = linger(clock, runs)
        linger.update(Self.snapshot([Self.job("xcode:1", .running)]), isLive: true)
        // Two windows show the job's popover; a release of a job never held changes nothing.
        linger.retain("xcode:1")
        linger.retain("xcode:1")
        linger.release("xcode:7")
        linger.update(Self.snapshot([], revision: 2), isLive: true)
        await clock.waitForSleepers(1)
        clock.advance(by: SlotQueueLinger.duration)
        #expect(await F.eventually { linger.expired == ["xcode:1"] })
        linger.release("xcode:1")
        #expect(ids(linger) == ["xcode:1"], "one window still shows its popover")
        linger.release("xcode:1")
        #expect(linger.entries.isEmpty)
    }

    @Test func aWaitingJobThatRanAndFinishedBetweenTwoPushesLingersOnceItsTimelineSaysSo() async {
        let clock = ManualClock(), runs = Runs()
        let finishedAt = Self.t0.addingTimeInterval(90)
        let linger = linger(clock, runs, now: finishedAt)
        linger.update(Self.snapshot([Self.job("xcode:1", .waiting), Self.job("xcode:2", .waiting)]), isLive: true)
        // xcode:1 was admitted and finished between pushes; xcode:2 was cancelled before it ever ran.
        runs.answer = [Self.ended("xcode:1", exit: 0), Self.ended("xcode:2", exit: nil, started: false)]
        linger.update(Self.snapshot([], revision: 2), isLive: true)
        #expect(linger.entries.isEmpty, "a vanished waiting job shows nothing until its timeline says it ran")
        #expect(await F.eventually { self.ids(linger) == ["xcode:1"] })
        #expect(linger.entries.first?.finish == .exit(0))
        #expect(linger.entries.first?.finishedAt == finishedAt)
        // It lingers like any finished job.
        await clock.waitForSleepers(1)
        clock.advance(by: SlotQueueLinger.duration)
        #expect(await F.eventually { linger.entries.isEmpty })
    }

    @Test func aVanishedWaitingJobWithoutATimelineIsDroppedOnceTheLookupGivesUp() async {
        let clock = ManualClock(), runs = Runs()
        let linger = linger(clock, runs)
        linger.update(Self.snapshot([Self.job("xcode:1", .waiting)]), isLive: true)
        runs.answer = []
        linger.update(Self.snapshot([], revision: 2), isLive: true)
        for attempt in 1..<SlotQueueLinger.exitAttempts {
            #expect(await F.eventually { runs.calls == attempt })
            await clock.waitForSleepers(1)
            clock.advance(by: SlotQueueLinger.exitRetry)
        }
        #expect(await F.eventually { runs.calls == SlotQueueLinger.exitAttempts })
        // Found later, it no longer counts: the lookup is over.
        runs.answer = [Self.ended("xcode:1", exit: 0)]
        #expect(await F.eventually { clock.sleeperCount == 0 })
        #expect(linger.entries.isEmpty)
    }

    /// A lookup cancelled by a disconnect whose request answers late must not touch the next connection's lookup: here
    /// it would clear the new lookup's "go round again", so the job that finished meanwhile got fewer tries.
    @Test func aCancelledLookupsLateAnswerLeavesTheNextLookupAlone() async {
        let clock = ManualClock(), runs = Runs()
        runs.holdFirst = true
        let linger = linger(clock, runs)
        linger.update(Self.snapshot([Self.job("xcode:1", .running)]), isLive: true)
        linger.update(Self.snapshot([], revision: 2), isLive: true)
        #expect(await F.eventually { runs.calls == 1 })
        // Disconnected and back: a new baseline, then two jobs finish while the first lookup's request still hangs.
        linger.update(.empty, isLive: false)
        linger.update(Self.snapshot([Self.job("xcode:2", .running), Self.job("xcode:3", .running)], revision: 3), isLive: true)
        runs.answer = [SlotTimelineSummary(jobID: "xcode:2", pool: "xcode", ended: false)]
        linger.update(Self.snapshot([Self.job("xcode:3", .running)], revision: 4), isLive: true)
        #expect(await F.eventually { runs.calls == 2 })
        linger.update(Self.snapshot([], revision: 5), isLive: true)
        runs.releaseFirst()
        // xcode:3 finished during the lookup, so the lookup goes round again with fresh attempts: after its first answer
        // (call 2) one more pass resets the count, then `exitAttempts` more. Each wait: both timers + the retry.
        for _ in 0...SlotQueueLinger.exitAttempts {
            await clock.waitForSleepers(3)
            clock.advance(by: SlotQueueLinger.exitRetry)
        }
        #expect(await F.eventually { runs.calls == 3 + SlotQueueLinger.exitAttempts })
        #expect(await F.eventually { clock.sleeperCount == 2 }, "only the linger timers still sleep")
    }

    @Test func observingAQueueFeedsTheLingerUntilStopped() async {
        let source = FakeSlotSource(initial: Self.snapshot([Self.job("xcode:1", .running)]))
        let slots = SlotQueue(source: { source })
        let clock = ManualClock(), runs = Runs()
        let linger = linger(clock, runs)
        linger.observe(slots: slots)
        slots.start()
        #expect(await F.eventually { self.ids(linger) == ["xcode:1"] })
        source.push(Self.snapshot([], revision: 2))
        #expect(await F.eventually { linger.entries.first?.finish != nil }, "the finished job didn't linger")
        linger.stop()
        #expect(linger.entries.isEmpty)
        #expect(!linger.isObservingSlots)
        await slots.stop()
    }

    @Test func stopCancelsTimersAndLookups() async {
        let clock = ManualClock(), runs = Runs()
        let linger = linger(clock, runs)
        linger.update(Self.snapshot([Self.job("xcode:1", .running)]), isLive: true)
        linger.update(Self.snapshot([], revision: 2), isLive: true)
        await clock.waitForSleepers(1)
        linger.stop()
        #expect(await F.eventually { clock.sleeperCount == 0 })
    }
}
