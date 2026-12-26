import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// A scripted `SlotTimelineSource`: each follow takes the next scripted outcome; records unfollows.
final class FakeSlotTimelineSource: SlotTimelineSource, @unchecked Sendable {
    enum Outcome {
        case snapshot(SlotTimelineSnapshot)
        case failure(any Error)
    }

    private let state = Mutex<(outcomes: [Outcome], follows: Int, unfollows: [String], continuation: AsyncStream<SlotTimelineDelta>.Continuation?)>(
        ([], 0, [], nil)
    )
    let runs = Mutex<Result<[SlotTimelineSummary], ProtocolError>>(.success([]))

    init(_ outcomes: [Outcome]) { state.withLock { $0.outcomes = outcomes } }

    var follows: Int { state.withLock { $0.follows } }
    var unfollows: [String] { state.withLock { $0.unfollows } }

    /// Pushes to the current follow's stream.
    func push(_ delta: SlotTimelineDelta) { _ = state.withLock { $0.continuation }?.yield(delta) }

    /// Ends the current follow's stream (a lost connection).
    func drop() { state.withLock { $0.continuation }?.finish() }

    func followSlotTimeline(job: String) async throws -> (snapshot: SlotTimelineSnapshot, events: AsyncStream<SlotTimelineDelta>) {
        let (stream, continuation) = AsyncStream.makeStream(of: SlotTimelineDelta.self)
        let outcome: Outcome? = state.withLock {
            $0.follows += 1
            $0.continuation = continuation
            return $0.outcomes.isEmpty ? nil : $0.outcomes.removeFirst()
        }
        switch outcome {
        case .snapshot(let snapshot): return (snapshot, stream)
        case .failure(let error): throw error
        case nil: throw ClientError.connectionClosed
        }
    }

    /// While set, `unfollowSlotTimeline` and `slotTimelines` wait until cancelled or cleared (a stalled link).
    let hangs = Mutex(false)

    func unfollowSlotTimeline(job: String) async throws {
        state.withLock { $0.unfollows.append(job) }
        while hangs.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
    }

    func slotTimelines() async throws -> [SlotTimelineSummary] {
        while hangs.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
        return try runs.withLock { $0 }.get()
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct SlotTimelineTests {
    static let at = Date(timeIntervalSince1970: 7)

    static func snapshot(lines: [String] = ["a"], ended: Bool = false, exit: Int32? = nil, trimmed: Bool? = nil) -> SlotTimelineSnapshot {
        SlotTimelineSnapshot(
            jobID: "xcode:1", followID: 1, meta: SlotTimelineMeta(pool: "xcode", seq: 1, pid: 9, label: "test"),
            events: [SlotTimelineEvent(at: at, kind: "admitted")], samples: [], lines: lines, ended: ended, exit: exit, trimmed: trimmed
        )
    }

    /// Never sleeps for real: a backoff waits until cancelled.
    static let noSleep: @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3600)) }

    private func waitUntil(_ condition: @MainActor () -> Bool) async -> Bool {
        await waitFor(condition)
    }

    private func model(_ source: FakeSlotTimelineSource, sleep: @escaping @Sendable (Duration) async throws -> Void = noSleep) -> SlotTimeline {
        SlotTimeline(jobID: "xcode:1", source: { source }, sleep: sleep)
    }

    @Test func snapshotThenDeltasInOrderThenTheEndUnfollows() async throws {
        let source = FakeSlotTimelineSource([.snapshot(Self.snapshot())])
        let timeline = model(source)
        #expect(timeline.phase == .loading)
        timeline.start()
        #expect(await waitUntil { timeline.phase == .live })
        #expect(timeline.meta?.label == "test")
        #expect(timeline.lines == ["a"])
        source.push(SlotTimelineDelta(jobID: "xcode:1", followID: 1, events: [SlotTimelineEvent(at: Self.at, kind: "test", name: "t")], lines: ["b"]))
        source.push(SlotTimelineDelta(
            jobID: "xcode:1", followID: 1, samples: [SlotTimelineSample(at: Self.at, cpuPercent: 5, footprintBytes: 1, processes: 1)], lines: ["c"]
        ))
        source.push(SlotTimelineDelta(jobID: "xcode:1", followID: 1, lines: ["d"], skipped: true, ended: true, exit: 4))
        #expect(await waitUntil { timeline.phase == .ended })
        #expect(timeline.lines == ["a", "b", "c", "d"])
        #expect(timeline.events.map(\.kind) == ["admitted", "test"])
        #expect(timeline.samples.count == 1)
        #expect(timeline.linesSkipped)
        #expect(timeline.exit == 4)
        #expect(timeline.ended)
        #expect(await waitUntil { source.unfollows == ["xcode:1"] }, "an ended run lets go of the daemon's follow")
        await timeline.stop()
        #expect(source.follows == 1, "never re-follows an ended run")
    }

    @Test func anEndedSnapshotIsFinalAtOnce() async throws {
        let source = FakeSlotTimelineSource([.snapshot(Self.snapshot(ended: true, exit: 0, trimmed: true))])
        let timeline = model(source)
        timeline.start()
        #expect(await waitUntil { timeline.phase == .ended })
        #expect(timeline.exit == 0)
        #expect(timeline.linesSkipped, "a trimmed snapshot misses lines")
        #expect(await waitUntil { source.unfollows == ["xcode:1"] })
        await timeline.stop()
    }

    @Test func aLostStreamReconnectsAndTheNewSnapshotReplacesTheContent() async throws {
        let source = FakeSlotTimelineSource([.snapshot(Self.snapshot(lines: ["old"])), .snapshot(Self.snapshot(lines: ["new"]))])
        let slept = Mutex(0)
        let timeline = model(source) { _ in slept.withLock { $0 += 1 } }
        timeline.start()
        #expect(await waitUntil { timeline.phase == .live })
        source.push(SlotTimelineDelta(jobID: "xcode:1", followID: 1, lines: ["more"]))
        #expect(await waitUntil { timeline.lines == ["old", "more"] })
        source.drop()
        #expect(await waitUntil { source.follows == 2 && timeline.phase == .live })
        #expect(timeline.lines == ["new"])
        #expect(slept.withLock { $0 } == 1)
        await timeline.stop()
        #expect(source.unfollows == ["xcode:1"])
    }

    @Test func aMissingTimelineIsUnavailableWithoutRetrying() async throws {
        let source = FakeSlotTimelineSource([.failure(ProtocolError(code: .notFound, message: "No timeline for job xcode:1"))])
        let timeline = model(source)
        timeline.start()
        #expect(await waitUntil { timeline.phase == .unavailable("No timeline for job xcode:1") })
        await timeline.stop()
        #expect(source.follows == 1)
    }

    @Test func otherFailuresBackOffAndKeepTrying() async throws {
        let source = FakeSlotTimelineSource([.failure(ProtocolError(code: .internalError, message: "x")), .snapshot(Self.snapshot())])
        let timeline = model(source) { _ in }
        timeline.start()
        #expect(await waitUntil { timeline.phase == .live })
        #expect(source.follows == 2)
        await timeline.stop()
    }

    @Test func linesBeyondTheCapDropTheOldestAndSaySkipped() async throws {
        let source = FakeSlotTimelineSource([.snapshot(Self.snapshot(lines: (0..<SlotTimeline.maxLines).map(String.init)))])
        let timeline = model(source)
        timeline.start()
        #expect(await waitUntil { timeline.phase == .live })
        #expect(!timeline.linesSkipped)
        source.push(SlotTimelineDelta(jobID: "xcode:1", followID: 1, lines: ["last"]))
        #expect(await waitUntil { timeline.lines.last == "last" })
        #expect(timeline.lines.count == SlotTimeline.maxLines)
        #expect(timeline.lines.first == "1")
        #expect(timeline.linesSkipped)
        #expect(timeline.firstLineNumber == 1, "a line keeps its number when older ones drop (#707)")
        await timeline.stop()
    }

    /// #707: `firstLineNumber + index` names a line stably while deltas append and the cap drops; a new snapshot
    /// replaces the content and numbers from 0 again.
    @Test func lineNumbersStayWithTheirLinesUntilASnapshotReplacesThem() async throws {
        let first = Self.snapshot(lines: (0..<(SlotTimeline.maxLines - 1)).map(String.init))
        let source = FakeSlotTimelineSource([.snapshot(first), .snapshot(Self.snapshot(lines: ["new"]))])
        let timeline = model(source) { _ in }
        timeline.start()
        #expect(await waitUntil { timeline.phase == .live })
        #expect(timeline.firstLineNumber == 0)
        source.push(SlotTimelineDelta(jobID: "xcode:1", followID: 1, lines: ["a", "b", "c"]))
        #expect(await waitUntil { timeline.lines.last == "c" })
        #expect(timeline.firstLineNumber == 2)
        #expect(timeline.lines.first == "2")
        source.drop()
        #expect(await waitUntil { timeline.lines == ["new"] })
        #expect(timeline.firstLineNumber == 0)
        await timeline.stop()
    }

    @Test func theRegistrySharesOneModelPerJobAndTheLastReleaseUnfollows() async throws {
        let source = FakeSlotTimelineSource([.snapshot(Self.snapshot())])
        let registry = SlotTimelineRegistry { SlotTimeline(jobID: $0, source: { source }, sleep: Self.noSleep) }
        let one = registry.acquire("xcode:1")
        let two = registry.acquire("xcode:1")
        #expect(one === two)
        #expect(await waitUntil { one.phase == .live })
        registry.release("xcode:1")
        await registry.settle()
        #expect(source.unfollows.isEmpty, "still shown elsewhere")
        registry.release("xcode:1")
        await registry.settle()
        #expect(source.unfollows == ["xcode:1"])
        #expect(registry.existing("xcode:1") == nil)
    }

    @Test func cancellationWhileFollowingEndsTheLoopQuietly() async throws {
        let source = FakeSlotTimelineSource([.failure(CancellationError())])
        let timeline = model(source)
        timeline.start()
        #expect(await waitUntil { source.follows == 1 })
        await timeline.stop()
        #expect(timeline.phase == .loading)
        #expect(source.follows == 1)
    }

    @Test func stopDuringTheBackoffEndsIt() async throws {
        let source = FakeSlotTimelineSource([.failure(ProtocolError(code: .internalError, message: "x"))])
        let timeline = model(source)
        timeline.start()
        #expect(await waitUntil { timeline.phase == .reconnecting })
        await timeline.stop()
        #expect(source.follows == 1)
        #expect(source.unfollows == ["xcode:1"])
    }

    /// The store wiring: no connection yet -> no source, so the model waits in its backoff and the runs list fails.
    @Test func theStoreWiringReadsTheStoresClient() async throws {
        let store = DaemonStore(connector: ScriptedConnector(), sleep: SleepGate().sleeper)
        let registry = SlotTimelineRegistry(store: store)
        let timeline = registry.acquire("xcode:1")
        #expect(await waitUntil { timeline.phase == .reconnecting })
        registry.release("xcode:1")
        await registry.settle()
        let recent = SlotRecentRuns(store: store)
        await recent.load()
        #expect(recent.failure != nil)
    }

    @Test func stopDoesNotWaitForAStalledUnfollow() async throws {
        let source = FakeSlotTimelineSource([.snapshot(Self.snapshot())])
        source.hangs.withLock { $0 = true }
        // The farewell wait uses the injected sleep: an instant one stands for the limit passing.
        let timeline = model(source) { _ in }
        timeline.start()
        #expect(await waitUntil { timeline.phase == .live })
        await timeline.stop()
        // stop() returned at the (instant) limit; the unfollow it started still goes out, maybe just after (#1234).
        #expect(await waitUntil { source.unfollows == ["xcode:1"] })
    }

    @Test func aModelDroppedWithoutStopEndsItsLoop() async throws {
        let source = FakeSlotTimelineSource([.snapshot(Self.snapshot()), .snapshot(Self.snapshot())])
        var timeline: SlotTimeline? = model(source) { _ in }
        weak let dropped = timeline
        timeline?.start()
        #expect(await waitUntil { dropped?.phase == .live })
        timeline = nil
        #expect(dropped == nil, "the loop holds it weakly")
        // Its stream ends: a loop still running would back off (instantly here) and follow again.
        source.drop()
        source.push(SlotTimelineDelta(jobID: "xcode:1", followID: 1))
        #expect(await staysFalse(for: .milliseconds(200)) { source.follows > 1 }, "a dropped model never re-follows")
    }

    @Test func aLoadWithNoConnectionClearsLoadingLeftByAnOlderOne() async throws {
        let source = FakeSlotTimelineSource([])
        source.hangs.withLock { $0 = true }
        let available = Mutex(true)
        let recent = SlotRecentRuns(source: { available.withLock { $0 } ? source : nil })
        async let first: Void = recent.load()
        #expect(await waitUntil { recent.isLoading })
        available.withLock { $0 = false }
        await recent.load()
        #expect(!recent.isLoading)
        #expect(recent.failure != nil)
        source.hangs.withLock { $0 = false }
        _ = await first
        #expect(!recent.isLoading, "the older answer is dropped and leaves it clear")
    }

    /// #1615: a second run is judged after it left the queue.
    @Test func recentRunsAreLoadedAgainUntilASecondRunIsJudged() async {
        let source = FakeSlotTimelineSource([])
        func answer(_ rerun: SlotRerun?) {
            source.runs.withLock { $0 = .success([SlotTimelineSummary(jobID: "xcode:2", pool: "xcode", ended: true, exit: 1, rerun: rerun)]) }
        }
        answer(nil)
        let recent = SlotRecentRuns(source: { source }), clock = ManualClock()
        await recent.load()
        answer(.running)
        let settling = Task { await recent.settle(clock: clock) }
        let pump = Task {
            while !Task.isCancelled {
                clock.advance(by: .seconds(5))
                await Task.yield()
            }
        }
        defer { pump.cancel() }
        #expect(await waitUntil { recent.runs.first?.rerun == .running })
        answer(.passed)
        await settling.value
        #expect(recent.runs.first?.rerun == .passed)
        let cancelled = Task { await recent.settle(clock: ManualClock()) }
        cancelled.cancel()
        await cancelled.value
        #expect(recent.failure == nil)
    }

    @Test func recentRunsLoadsAndKeepsTheLastListOnFailure() async throws {
        let source = FakeSlotTimelineSource([])
        let run = SlotTimelineSummary(jobID: "xcode:2", pool: "xcode", ended: true, exit: 1)
        source.runs.withLock { $0 = .success([run]) }
        let recent = SlotRecentRuns(source: { source })
        await recent.load()
        #expect(recent.runs == [run])
        #expect(recent.failure == nil)
        #expect(!recent.isLoading)
        source.runs.withLock { $0 = .failure(ProtocolError(code: .internalError, message: "unreadable")) }
        await recent.load()
        #expect(recent.runs == [run])
        #expect(recent.failure == "unreadable")
        let offline = SlotRecentRuns(source: { nil })
        await offline.load()
        #expect(offline.failure != nil)
        #expect(offline.runs.isEmpty)
    }
}
