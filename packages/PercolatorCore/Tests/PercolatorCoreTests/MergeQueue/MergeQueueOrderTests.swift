import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// Places in the queue, two failing sessions in a row, and time (#1590, ADR 0061).
@Suite(.timeLimit(.minutes(1))) struct MergeQueueOrderTests {
    private func submit(_ queue: MergeQueue, _ session: Session) async throws -> MergeQueueEntry {
        try await queue.submit(MergeQueueSubmission(sessionID: session.id))
    }

    private func waiting(_ queue: MergeQueue, _ rig: MergeQueueRig) async throws -> [SessionID] {
        try await queue.entries(rig.project.id).filter { $0.state == .waiting }.map(\.sessionID)
    }

    // MARK: Places

    @Test func submittingAgainReplacesTheEntryInItsPlace() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let a = try await rig.session("a"), b = try await rig.session("b")
        let queue = try await rig.queue()
        try await queue.pause(rig.project.id)
        let first = try await submit(queue, a)
        _ = try await submit(queue, b)
        try await rig.commit(["more.txt": "m\n"], "more", in: rig.checkout(a))
        let second = try await submit(queue, a)
        #expect(try await waiting(queue, rig) == [a.id, b.id])
        #expect(await queue.entry(first.id, in: rig.project.id) == nil)
        #expect(try await rig.keptRefs().count == 2)
        try await queue.resume(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        #expect(await queue.state(of: second) == .landed)
        #expect(try await rig.log() == ["b", "more", "a", "init"])
    }

    @Test func aRunningEntryIsReplacedByTheNewCommitWhichGoesNext() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        rig.approve("test -e more.txt || { touch '\(rig.temp.path)/started'; sleep 600; }")
        let a = try await rig.session("a"), b = try await rig.session("b", ["b.txt": "b\n", "more.txt": "b\n"])
        let queue = try await rig.queue()
        _ = try await submit(queue, a)
        #expect(await waitFor { rig.exists("started") })
        _ = try await submit(queue, b)
        try await rig.commit(["more.txt": "b\n"], "more", in: rig.checkout(a))
        let second = try await submit(queue, a)
        await queue.waitUntilIdle(rig.project.id)
        #expect(await queue.state(of: second) == .landed)
        #expect(rig.probe.landed.map(\.sessionID).first == a.id)
        #expect(try await rig.log().suffix(3) == ["more", "a", "init"])
    }

    /// Returned work goes next, three times in a row, then to the back.
    @Test func resubmissionsGoNextThreeTimes() async throws {
        let rig = try await MergeQueueRig.make(verify: "test -e good.txt")
        defer { rig.f.temp.remove() }
        let bad = try await rig.session("bad"), other = try await rig.session("other")
        let queue = try await rig.queue()
        // Only the first of the queue runs each round.
        rig.probe.whileReturning.value = { try? await queue.pause(rig.project.id) }
        for round in 1 ... 5 {
            rig.date.value += 60
            try await queue.pause(rig.project.id)
            if round == 1 { _ = try await submit(queue, bad) }
            if round > 1 {
                if round == 2 { _ = try await submit(queue, other) }
                try await rig.commit(["try.txt": "\(round)\n"], "try \(round)", in: rig.checkout(bad))
                let entry = try await submit(queue, bad)
                #expect(entry.returns == (round < 5 ? round - 1 : 0))
                #expect(try await waiting(queue, rig) == (round < 5 ? [bad.id, other.id] : [other.id, bad.id]))
            }
            if round == 5 { break }
            rig.probe.state.withLock { $0.returned = [] }
            try await queue.resume(rig.project.id)
            await queue.waitUntilIdle(rig.project.id)
            #expect(rig.probe.returned.map(\.sessionID) == [bad.id])
        }
    }

    /// Work submitted while an entry ran never overtakes it when a pause cuts that run short.
    @Test func anInterruptedEntryStaysAheadOfLaterOnes() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        rig.approve("test ! -e b.txt || test -e '\(rig.temp.path)/go' || { touch '\(rig.temp.path)/started'; sleep 600; }")
        let a = try await rig.session("a"), b = try await rig.session("b"), c = try await rig.session("c")
        let queue = try await rig.queue()
        try await queue.pause(rig.project.id)
        for session in [a, b] { _ = try await submit(queue, session) }
        try await queue.resume(rig.project.id)
        #expect(await waitFor { rig.exists("started") })
        _ = try await submit(queue, c)
        try await queue.pause(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        #expect(try await waiting(queue, rig) == [b.id, c.id])
        try rig.touch("go")
        try await queue.resume(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        #expect(rig.probe.landed.map(\.sessionID) == [a.id, b.id, c.id])
    }

    /// Nobody is sent to fix a failure while the target itself is under suspicion.
    @Test func noReturnIsDeliveredWhileTheTargetIsChecked() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        rig.approve("test -e a.txt -o -e b.txt && exit 1; touch '\(rig.temp.path)/alone'; while [ ! -e '\(rig.temp.path)/go' ]; do sleep 0.05; done")
        let a = try await rig.session("a"), b = try await rig.session("b")
        let queue = try await rig.queue()
        try await queue.pause(rig.project.id)
        for session in [a, b] { _ = try await submit(queue, session) }
        try await queue.resume(rig.project.id)
        #expect(await waitFor { rig.exists("alone") })
        await queue.deliverReturned(rig.project.id)
        #expect(rig.probe.returned.map(\.sessionID) == [a.id])
        try rig.touch("go")
        await queue.waitUntilIdle(rig.project.id)
        #expect(rig.probe.returned.map(\.sessionID) == [a.id, b.id])
    }

    /// A delivery asked for while another is under way isn't lost.
    @Test func aDeliveryDuringAnotherRunsAfterIt() async throws {
        let rig = try await MergeQueueRig.make(verify: "false")
        defer { rig.f.temp.remove() }
        rig.probe.state.withLock { $0.takesReturns = false }
        let queue = try await rig.queue()
        let entry = try await queue.land(try await rig.session("a"))
        let calls = Shared(0)
        rig.probe.whileReturning.value = {
            calls.value += 1
            guard calls.value == 1 else { return }
            await queue.deliverReturned(rig.project.id)
            rig.probe.whileReturning.value = { rig.probe.state.withLock { $0.takesReturns = true } }
        }
        await queue.deliverReturned(rig.project.id)
        #expect(rig.probe.returned.map(\.id) == [entry.id])
    }

    @Test func aReturnTheSessionCantTakeIsKeptAndOfferedAgain() async throws {
        let rig = try await MergeQueueRig.make(verify: "false")
        defer { rig.f.temp.remove() }
        rig.probe.state.withLock { $0.takesReturns = false }
        let first = try await rig.queue()
        let entry = try await first.land(try await rig.session("a"))
        #expect(entry.undelivered)
        await first.stop()
        rig.probe.state.withLock { $0.takesReturns = true }
        let next = try await rig.queue()
        await next.waitUntilIdle(rig.project.id)
        #expect(rig.probe.returned.map(\.id) == [entry.id])
        await next.deliverReturned(rig.project.id)
        #expect(rig.probe.returned.count == 1)
    }

    // MARK: The target alone

    @Test func twoSessionsFailingInARowCheckTheTargetAlone() async throws {
        let rig = try await MergeQueueRig.make(verify: "exit 1")
        defer { rig.f.temp.remove() }
        let a = try await rig.session("a"), b = try await rig.session("b"), c = try await rig.session("c")
        let queue = try await rig.queue()
        try await queue.pause(rig.project.id)
        for session in [a, b, c] { _ = try await submit(queue, session) }
        try await queue.resume(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        let tip = try await rig.tip()
        #expect(rig.runs.count == 3)
        #expect(rig.runs.last == "\(tip) \(tip) []")
        #expect(rig.probe.paused.map(\.reason) == [.target])
        #expect(rig.probe.returned.map(\.sessionID) == [a.id, b.id])
        #expect(try await waiting(queue, rig) == [c.id])
    }

    @Test func aTargetThatPassesAloneLetsTheQueueGoOn() async throws {
        let rig = try await MergeQueueRig.make(verify: "test ! -e bad.txt")
        defer { rig.f.temp.remove() }
        let a = try await rig.session("a", ["bad.txt": "a\n"]), b = try await rig.session("b", ["bad.txt": "b\n"]), c = try await rig.session("c")
        let queue = try await rig.queue()
        try await queue.pause(rig.project.id)
        for session in [a, b, c] { _ = try await submit(queue, session) }
        try await queue.resume(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        #expect(rig.runs.count == 4)
        #expect(rig.probe.paused.isEmpty)
        #expect(rig.probe.returned.map(\.sessionID) == [a.id, b.id])
        #expect(rig.probe.landed.map(\.sessionID) == [c.id])
    }

    @Test func aTargetCheckThatCouldNotRunIsTriedAgain() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        rig.approve("test -e bad.txt && exit 1; test -e '\(rig.temp.path)/alone' && exit 0; touch '\(rig.temp.path)/alone'; exit 75")
        let a = try await rig.session("a", ["bad.txt": "a\n"]), b = try await rig.session("b", ["bad.txt": "b\n"])
        let queue = try await rig.queue()
        try await queue.pause(rig.project.id)
        for session in [a, b] { _ = try await submit(queue, session) }
        try await queue.resume(rig.project.id)
        #expect(await waitFor { rig.runs.count == 3 })
        #expect(await rig.pump(.seconds(10)) { rig.runs.count == 4 })
        await queue.waitUntilIdle(rig.project.id)
        #expect(rig.probe.returned.map(\.sessionID) == [a.id, b.id])
        #expect(rig.probe.paused.isEmpty)
    }

    @Test func oneSessionFailingTwiceDoesntBlameTheTarget() async throws {
        let rig = try await MergeQueueRig.make(verify: "exit 1")
        defer { rig.f.temp.remove() }
        let a = try await rig.session("a")
        let queue = try await rig.queue()
        for round in 1 ... 2 {
            try await rig.commit(["a.txt": "\(round)\n"], "try", in: rig.checkout(a))
            try await queue.land(a)
        }
        #expect(rig.runs.count == 2)
        #expect(rig.probe.paused.isEmpty)
    }

    // MARK: Pause

    @Test func aPauseStopsTheChecksAndKeepsThePlace() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        rig.approve("test -e '\(rig.temp.path)/go' || { touch '\(rig.temp.path)/started'; sleep 600; }")
        let queue = try await rig.queue()
        let entry = try await submit(queue, try await rig.session("a"))
        #expect(await waitFor { rig.exists("started") })
        try await queue.pause(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        #expect(await queue.state(of: entry) == .waiting)
        #expect(rig.probe.returned.isEmpty)
        try rig.touch("go")
        // The time shown is the new run's, not the pause's.
        rig.date.value += 3600
        try await queue.resume(rig.project.id)
        await queue.waitUntilIdle(rig.project.id)
        let landed = try #require(await queue.entry(entry.id, in: rig.project.id))
        #expect(landed.state == .landed && landed.shown.startedAt == rig.date.value)
        #expect(landed.startedAt == rig.date.value.addingTimeInterval(-3600))
        // Its builds before the pause are still its own (#1609).
        let span = MergeQueueLandingSpan(
            projectID: rig.project.id, sessionID: entry.sessionID, start: rig.date.value.addingTimeInterval(-3600), end: landed.finishedAt)
        #expect(await queue.landingSpans() == [span])
    }

    // MARK: Time

    @Test func exit75IsTriedAgainWithGrowingGapsThenPauses() async throws {
        let rig = try await MergeQueueRig.make(verify: "echo full; exit 75")
        defer { rig.f.temp.remove() }
        let queue = try await rig.queue()
        let misses = Shared(0)
        await queue.setHook { point, _ in if point == .couldNotRun { misses.value += 1 } }
        let entry = try await submit(queue, try await rig.session("a"))
        for (run, gap) in MergeQueue.couldNotRunGaps.enumerated() {
            #expect(await waitFor { misses.value == run + 1 })
            // The command's stall check is off the clock: only the wait for the next try is left on the clock.
            #expect(await waitFor { rig.clock.sleeperCount == 1 })
            rig.clock.advance(by: gap - .seconds(1))
            #expect(await staysFalse(for: .milliseconds(100)) { rig.runs.count > run + 1 })
            rig.clock.advance(by: .seconds(1))
        }
        await queue.waitUntilIdle(rig.project.id)
        #expect(rig.runs.count == 4)
        #expect(await queue.state(of: entry) == .waiting)
        #expect(rig.probe.paused.map(\.reason) == [.couldNotRun])
        #expect(rig.probe.paused.first?.output == "full\n")
        #expect(rig.probe.returned.isEmpty)
    }

    @Test func checksWithoutOutputOrBuildStallAfterHalfAnHour() async throws {
        let rig = try await MergeQueueRig.make(verify: "echo begun; sleep 600")
        defer { rig.f.temp.remove() }
        rig.probe.state.withLock { $0.isBuilding = true }
        let queue = try await rig.queue()
        let entry = try await submit(queue, try await rig.session("a"))
        #expect(await waitFor { rig.runs.count == 1 })
        // A build queued or running for hours is a sign of life.
        #expect(await rig.pump(.seconds(20 * 60)) { rig.probe.buildChecks > 10 })
        #expect(await queue.state(of: entry) == .verifying)
        rig.probe.state.withLock { $0.isBuilding = false }
        #expect(await rig.pump(.seconds(60)) { await queue.state(of: entry) == .returned })
        await queue.waitUntilIdle(rig.project.id)
        let failure = try #require(rig.probe.returned.first?.failure)
        #expect(failure.kind == .stalled && failure.output == "begun\n")
        #expect(failure.message.contains("30 min"))
    }

    @Test func outputKeepsACommandAlive() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let clock = ManualClock()
        let log = temp.url.appending(path: "log")
        try Data("a".utf8).write(to: log)
        var quiet = StallWatch.Quiet(log: log, clock: clock)
        clock.advance(by: .seconds(29 * 60))
        #expect(await !quiet.isOver { false })
        try Data("ab".utf8).write(to: log)
        clock.advance(by: .seconds(29 * 60))
        #expect(await !quiet.isOver { false })
        clock.advance(by: .seconds(29 * 60))
        #expect(await !quiet.isOver { false })
        clock.advance(by: .seconds(60))
        #expect(await quiet.isOver { false })
    }

    /// Sleep of the Mac doesn't count towards a stall: the daemon's clock stops with it.
    @Test func theDefaultClockStopsWhileTheMacSleeps() async throws {
        let rig = try await MergeQueueRig.make()
        defer { rig.f.temp.remove() }
        let queue = MergeQueue(manager: rig.f.manager, worktrees: WorktreeService(), database: nil, paths: rig.f.paths, host: rig.probe.host)
        #expect(await queue.clock is SuspendingClock)
        // Without a database nothing is queued.
        let session = try await rig.session("a")
        await #expect(throws: ProtocolError.self) { try await queue.submit(MergeQueueSubmission(sessionID: session.id)) }
        #expect(try await rig.keptRefs().isEmpty)
    }
}
