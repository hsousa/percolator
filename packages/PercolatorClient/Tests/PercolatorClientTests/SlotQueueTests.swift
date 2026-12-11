import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor
@Suite(.timeLimit(.minutes(1))) struct SlotQueueTests {
    typealias T = SlotStatusTests

    static func snap(_ revision: UInt64, jobs: [SlotJob] = []) -> SlotSnapshot {
        SlotSnapshot(revision: revision, pools: [], jobs: jobs)
    }

    private func make(_ source: FakeSlotSource?) -> SlotQueue {
        SlotQueue(source: { source }, backoff: .standard, sleep: { _ in try await Task.sleep(for: .milliseconds(5)) })
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        _ = await waitFor(condition)
    }

    @Test(.timeLimit(.minutes(1))) func appliesInitialAndPushes() async {
        let source = FakeSlotSource()
        let (events, continuation) = AsyncStream.makeStream(of: SlotSnapshot.self)
        source.enqueue(.stream(Self.snap(1), events))
        let queue = make(source)
        queue.start()
        await waitUntil { queue.snapshot.revision == 1 }
        continuation.yield(Self.snap(2, jobs: [
            T.job("xcode:1", state: .running, admittedAgo: 1), T.job("xcode:2", state: .waiting, position: 1, session: nil)
        ]))
        await waitUntil { queue.snapshot.revision == 2 }
        #expect(queue.runningCount == 1)
        #expect(queue.waitingCount == 1)
        #expect(queue.status(for: T.mine)?.job.id == "xcode:1")
        continuation.finish()
        await queue.stop()
        #expect(source.unfollows == 1)
    }

    /// A row reads only its own session's status (#633): a push that changes another session's jobs, or only the
    /// revision, doesn't re-run it.
    @Test(.timeLimit(.minutes(1))) func aPushWakesOnlyTheSessionsWhoseStatusChanged() async {
        let other = SessionID(host: T.host, local: "other")
        let source = FakeSlotSource()
        let (events, continuation) = AsyncStream.makeStream(of: SlotSnapshot.self)
        let mineJob = T.job("xcode:1", state: .running, admittedAgo: 1)
        source.enqueue(.stream(Self.snap(1, jobs: [mineJob]), events))
        let queue = make(source)
        queue.start()
        await waitUntil { queue.snapshot.revision == 1 }
        let mine = Woken { _ = queue.status(for: T.mine) }
        let others = Woken { _ = queue.status(for: other) }
        #expect(queue.status(for: other) == nil)

        continuation.yield(Self.snap(2, jobs: [mineJob]))
        await waitUntil { queue.snapshot.revision == 2 }
        continuation.yield(Self.snap(3, jobs: [mineJob, T.job("xcode:2", state: .waiting, position: 1, session: other)]))
        await waitUntil { queue.snapshot.revision == 3 }
        #expect(!mine.value)
        #expect(others.value)
        #expect(queue.status(for: other)?.job.id == "xcode:2")

        // Losing the stream empties every status.
        continuation.finish()
        await waitUntil { queue.status(for: T.mine) == nil }
        #expect(queue.status(for: T.mine) == nil)
        #expect(queue.status(for: other) == nil)
        await queue.stop()
    }

    /// The transcript's pick (#1113) skips a terminal's job, which outranks the agent's in the session's pick; its cell
    /// wakes only on a change of its own.
    @Test(.timeLimit(.minutes(1))) func theAgentStatusSkipsJobsOutsideEveryAgent() {
        var terminal = T.job("xcode:1", state: .running, admittedAgo: 60)
        terminal.outsideAgents = true
        let waiting = T.job("xcode:2", state: .waiting, position: 1)
        let queue = make(nil)
        queue.apply(Self.snap(1, jobs: [terminal]))
        #expect(queue.status(for: T.mine)?.job.id == "xcode:1")
        #expect(queue.agentStatuses(for: T.mine).isEmpty)

        let agent = Woken { _ = queue.agentStatuses(for: T.mine) }
        queue.apply(Self.snap(2, jobs: [terminal]))
        #expect(!agent.value)
        queue.apply(Self.snap(3, jobs: [terminal, waiting]))
        #expect(agent.value)
        #expect(queue.status(for: T.mine)?.job.id == "xcode:1")
        #expect(queue.agentStatuses(for: T.mine).map(\.job.id) == ["xcode:2"])
        #expect(queue.agentStatuses(for: T.mine).first?.phase == .waiting(position: 1, behind: terminal))

        queue.apply(Self.snap(4, jobs: [terminal]))
        #expect(queue.agentStatuses(for: T.mine).isEmpty)
    }

    /// The transcript gets every agent job of the session (#1140): a running one no longer hides a waiting one. Running
    /// first, then by position; each cell wakes only on a change of its own and empties when its jobs leave.
    @Test(.timeLimit(.minutes(1))) func theAgentStatusesListEveryAgentJob() throws {
        let other = SessionID(host: T.host, local: "other")
        let running = T.job("xcode:1", state: .running, admittedAgo: 60)
        let second = T.job("xcode:3", state: .waiting, position: 2)
        let first = T.job("xcode:2", state: .waiting, position: 1)
        let queue = make(nil)
        queue.apply(Self.snap(1, jobs: [second, running, first]))
        let mine = queue.agentStatuses(for: T.mine)
        #expect(mine.map(\.job.id) == ["xcode:1", "xcode:2", "xcode:3"])
        #expect(mine.map(\.phase) == [
            .running(since: try #require(running.admittedAt)),
            .waiting(position: 1, behind: running), .waiting(position: 2, behind: running)
        ])
        // The session's own row still picks one.
        #expect(queue.status(for: T.mine)?.job.id == "xcode:1")

        let woken = Woken { _ = queue.agentStatuses(for: T.mine) }
        queue.apply(Self.snap(2, jobs: [second, running, first, T.job("xcode:4", state: .waiting, position: 3, session: other)]))
        #expect(!woken.value)
        #expect(queue.agentStatuses(for: other).map(\.job.id) == ["xcode:4"])

        queue.apply(Self.snap(3, jobs: []))
        #expect(woken.value)
        #expect(queue.agentStatuses(for: T.mine).isEmpty)
        #expect(queue.agentStatuses(for: other).isEmpty)
    }

    /// An identical snapshot (same revision too) writes nothing; a new revision does.
    @Test(.timeLimit(.minutes(1))) func anIdenticalPushLeavesTheSnapshotAlone() {
        let queue = make(nil)
        queue.apply(Self.snap(1, jobs: [T.job("xcode:1", state: .running)]))
        let identical = Woken { _ = queue.snapshot }
        queue.apply(Self.snap(1, jobs: [T.job("xcode:1", state: .running)]))
        #expect(!identical.value)
        queue.apply(Self.snap(2, jobs: [T.job("xcode:1", state: .running)]))
        #expect(identical.value)
    }

    @Test(.timeLimit(.minutes(1))) func retryNowSkipsTheBackOffWhileNotLive() async {
        let box = SourceBox()
        let source = FakeSlotSource()
        let (events, continuation) = AsyncStream.makeStream(of: SlotSnapshot.self)
        source.enqueue(.stream(Self.snap(3), events))
        // No source yet (disconnected), and a back-off that never ends on its own.
        let queue = SlotQueue(source: { box.source }, backoff: .standard, sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        queue.start()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!queue.isLive)
        #expect(queue.isFollowing)
        box.source = source
        queue.retryNow()
        await waitUntil { queue.isLive }
        #expect(queue.snapshot.revision == 3)
        // Live: a retry leaves the follow alone.
        queue.retryNow()
        #expect(source.followCalls == 1)
        continuation.finish()
        await queue.stop()
        #expect(!queue.isFollowing)
    }

    @MainActor final class SourceBox {
        var source: FakeSlotSource?
    }

    @Test(.timeLimit(.minutes(1))) func lostConnectionEmptiesThenResubscribes() async {
        let source = FakeSlotSource()
        let (first, firstContinuation) = AsyncStream.makeStream(of: SlotSnapshot.self)
        let (second, secondContinuation) = AsyncStream.makeStream(of: SlotSnapshot.self)
        source.enqueue(.stream(Self.snap(5, jobs: [T.job("xcode:1", state: .running)]), first))
        source.enqueue(.networkFailure)
        source.enqueue(.stream(Self.snap(9), second))
        let queue = make(source)
        queue.start()
        await waitUntil { queue.snapshot.revision == 5 }
        firstContinuation.finish()
        await waitUntil { queue.snapshot.revision == 9 }
        #expect(source.followCalls == 3)
        #expect(queue.snapshot.jobs.isEmpty)
        secondContinuation.finish()
        await queue.stop()
    }

    @Test(.timeLimit(.minutes(1))) func snapshotIsEmptyWhileDisconnected() async {
        let source = FakeSlotSource()
        let (first, continuation) = AsyncStream.makeStream(of: SlotSnapshot.self)
        source.enqueue(.stream(Self.snap(5, jobs: [T.job("xcode:1", state: .running)]), first))
        let queue = make(source)
        queue.start()
        await waitUntil { queue.snapshot.revision == 5 }
        continuation.finish() // later follows fail
        await waitUntil { queue.snapshot == .empty }
        #expect(queue.snapshot == .empty)
        await queue.stop()
    }

    @Test(.timeLimit(.minutes(1))) func stopUnsubscribesAndEmptiesAndIgnoresLaterPushes() async {
        let source = FakeSlotSource()
        let (events, continuation) = AsyncStream.makeStream(of: SlotSnapshot.self)
        source.enqueue(.stream(Self.snap(1), events))
        let queue = make(source)
        queue.start()
        await waitUntil { queue.snapshot.revision == 1 }
        await queue.stop()
        #expect(source.unfollows == 1)
        #expect(queue.snapshot == .empty)
        continuation.yield(Self.snap(2))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(queue.snapshot == .empty)
    }

    @Test(.timeLimit(.minutes(1))) func nilSourceStaysEmpty() async {
        let queue = make(nil)
        queue.start()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(queue.snapshot == .empty)
        #expect(queue.runningCount == 0)
        await queue.stop()
    }

    @Test(.timeLimit(.minutes(1))) func prioritizeAndCancelForwardAndPropagateErrors() async throws {
        let source = FakeSlotSource()
        let queue = make(source)
        try await queue.prioritize(T.mine)
        try await queue.cancel(T.job("xcode:4", state: .waiting))
        #expect(source.prioritized == [T.mine])
        #expect(source.cancelled == ["xcode:4"])

        source.prioritizeError = ProtocolError(code: .notFound, message: "no")
        source.cancelError = ProtocolError(code: .notFound, message: "gone")
        await #expect(throws: ProtocolError.self) { try await queue.prioritize(T.mine) }
        await #expect(throws: ProtocolError.self) { try await queue.cancel(T.job("xcode:4", state: .waiting)) }

        let detached = make(nil)
        await #expect(throws: ClientError.self) { try await detached.prioritize(T.mine) }
    }
}

extension SlotQueueTests {
    /// Ties (no position, same admission) order by enqueue time then id, never by the snapshot's order: a reordered push
    /// wakes nothing and the same job keeps the fallback (#1140).
    @Test(.timeLimit(.minutes(1))) func agentJobsOrderTheSameWhateverTheSnapshotsOrder() {
        let jobs = [
            T.job("xcode:9", state: .waiting, enqueuedAgo: 30), T.job("xcode:8", state: .waiting, enqueuedAgo: 30),
            T.job("xcode:7", state: .waiting, enqueuedAgo: 60),
            T.job("xcode:2", state: .running, admittedAgo: 10), T.job("xcode:1", state: .running, admittedAgo: 10),
        ]
        let expected = ["xcode:1", "xcode:2", "xcode:7", "xcode:8", "xcode:9"]
        #expect(SlotStatus.ofAgentJobs(T.mine, in: Self.snap(1, jobs: jobs)).map(\.job.id) == expected)
        #expect(SlotStatus.ofAgentJobs(T.mine, in: Self.snap(1, jobs: jobs.reversed())).map(\.job.id) == expected)
    }
}
