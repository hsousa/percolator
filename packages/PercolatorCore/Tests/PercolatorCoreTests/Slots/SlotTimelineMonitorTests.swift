import Foundation
import PercolatorProtocol
import Slots
import SlotsClient
import Synchronization
import Testing
@testable import PercolatorCore

/// `xcslot follow` streams a test scripts line by line (`SlotTimelineStreaming`).
final class FakeTimelineStream: SlotTimelineStreaming {
    struct Started {
        let jobID: String
        let after: String?
        let environment: [String: String]
        let continuation: AsyncStream<String>.Continuation
        var stopped = false
    }

    struct Refused: Error {}

    private let state = Mutex<(started: [Started], refuse: Int, script: [[String]])>(([], 0, []))

    /// - Parameter script: lines each start prints at once, in order (a start past the script prints nothing yet).
    init(_ script: [[String]] = []) { state.withLock { $0.script = script } }

    func follow(jobID: String, after: String?, store: SlotStore, environment: [String: String]) throws -> SlotWatchChild {
        let (lines, continuation) = AsyncStream.makeStream(of: String.self)
        let index = try state.withLock { state -> Int in
            if state.refuse > 0 {
                state.refuse -= 1
                throw Refused()
            }
            state.started.append(Started(jobID: jobID, after: after, environment: environment, continuation: continuation))
            if !state.script.isEmpty { for line in state.script.removeFirst() { continuation.yield(line) } }
            return state.started.count - 1
        }
        return SlotWatchChild(
            lines: lines,
            stop: { [self] in
                state.withLock { $0.started[index].stopped = true }
                continuation.finish()
            },
            ended: { "exited" }
        )
    }

    var count: Int { state.withLock { $0.started.count } }
    func started(_ index: Int) -> Started { state.withLock { $0.started[index] } }
    func refuse(_ starts: Int) { state.withLock { $0.refuse = starts } }
    func write(_ index: Int, _ line: String) { _ = state.withLock { $0.started[index].continuation }.yield(line) }
    /// The child exits.
    func end(_ index: Int) { state.withLock { $0.started[index].continuation }.finish() }

    static let at = Date(timeIntervalSince1970: 5_000)

    static func snapshot(_ jobID: String = "xcode:1", ended: Bool = false, exit: Int32? = nil, cursor: String = "1.0.0.0.0") -> String {
        let meta = SlotsTimelineMeta(pool: "xcode", seq: 1, pid: 9, label: "test 1", command: "swift test", project: "p", worktree: "/w")
        return try! SlotsAPI.line(SlotsTimelineSnapshot(
            jobID: jobID, meta: meta, events: [SlotsTimelineEvent(at: at, kind: "queued")],
            samples: [SlotsTimelineSample(at: at, cpuPercent: 12, footprintBytes: 2048, processes: 3)], lines: ["one"], ended: ended,
            exit: exit, cursor: cursor
        ))
    }

    static func delta(
        _ lines: [String] = [], events: [SlotsTimelineEvent] = [], skipped: Bool? = nil, ended: Bool? = nil, exit: Int32? = nil,
        cursor: String
    ) -> String {
        try! SlotsAPI.line(SlotsTimelineDelta(jobID: "xcode:1", events: events, lines: lines, skipped: skipped, ended: ended, exit: exit, cursor: cursor))
    }
}

/// `SlotMonitor.followTimeline` / `timelines` over a fake `xcslot follow` and a fake `timelines` answer (#1059): the
/// daemon reads timelines only through xcslot's JSON.
@Suite(.timeLimit(.minutes(1))) struct SlotTimelineMonitorTests {
    struct Fixture {
        let rig: SlotRig
        let stream: FakeTimelineStream
        let control = FakeSlotQueueControl()
        let clock = ManualClock()
        let monitor: SlotMonitor

        init(_ script: [[String]] = [[FakeTimelineStream.snapshot()]]) async throws {
            rig = try await SlotRig.make()
            stream = FakeTimelineStream(script)
            monitor = SlotMonitor(
                store: rig.store, sessions: rig.state, pollInterval: TestTiming.beyondTheTimeLimit, clock: clock, control: control,
                timelineStream: stream
            )
        }
    }

    @Test func theSnapshotAndDeltasAreXcslotsLinesOnTheWire() async throws {
        let f = try await Fixture()
        defer { f.rig.temp.remove() }
        let follow = try await f.monitor.followTimeline("xcode:1")
        let snapshot = follow.snapshot
        #expect(snapshot.jobID == "xcode:1" && snapshot.followID == 0)
        #expect(snapshot.meta == SlotTimelineMeta(pool: "xcode", seq: 1, pid: 9, label: "test 1", command: "swift test", project: "p", worktree: "/w"))
        #expect(snapshot.events == [SlotTimelineEvent(at: FakeTimelineStream.at, kind: "queued")])
        #expect(snapshot.samples == [SlotTimelineSample(at: FakeTimelineStream.at, cpuPercent: 12, footprintBytes: 2048, processes: 3)])
        #expect(snapshot.lines == ["one"] && !snapshot.ended && snapshot.exit == nil)
        let started = f.stream.started(0)
        #expect(started.jobID == "xcode:1" && started.after == nil)
        #expect(started.environment["XCSLOT_MEMORY_PRESSURE"] == "normal", "the resolved environment")
        #expect(await f.monitor.timelineFollowCount == 1)
        f.stream.write(0, FakeTimelineStream.delta(["two"], skipped: true, cursor: "1.0.0.0.4"))
        #expect(await follow.next() == SlotTimelineDelta(jobID: "xcode:1", followID: 0, lines: ["two"], skipped: true))
        let exit = SlotsTimelineEvent(at: FakeTimelineStream.at, kind: "exit", exit: 2, seconds: 1)
        f.stream.write(0, FakeTimelineStream.delta(events: [exit], ended: true, exit: 2, cursor: "1.1.0.0.4.e2"))
        let last = try #require(await follow.next())
        #expect(last.ended == true && last.exit == 2 && last.events.map(\.kind) == ["exit"])
        #expect(await follow.next() == nil, "nothing follows the end")
        #expect(f.stream.started(0).stopped, "the child is stopped at the end")
        #expect(await f.monitor.timelineFollowCount == 0)
    }

    @Test func anEndedSnapshotIsTheWholeFollow() async throws {
        let f = try await Fixture([[FakeTimelineStream.snapshot(ended: true, exit: 0)]])
        defer { f.rig.temp.remove() }
        let follow = try await f.monitor.followTimeline("xcode:1")
        #expect(follow.snapshot.ended && follow.snapshot.exit == 0)
        #expect(await follow.next() == nil)
        #expect(f.stream.started(0).stopped)
        #expect(await f.monitor.timelineFollowCount == 0)
    }

    @Test func refusalsMapToProtocolErrors() async throws {
        let notFound = try SlotsAPI.line(SlotsQueueError(code: .notFound, message: "No timeline for job xcode:1"))
        let failed = try SlotsAPI.line(SlotsQueueError(code: .failed, message: "boom"))
        let f = try await Fixture([[notFound], [failed], ["garbage"], [#"{"api":2,"kind":"snapshot"}"#], [], [#"{"api":1,"kind":"later"}"#]])
        defer { f.rig.temp.remove() }
        await expectCode(.invalidRequest) { _ = try await f.monitor.followTimeline("xcode") }
        await expectCode(.invalidRequest) { _ = try await f.monitor.followTimeline("xcode:x") }
        await expectCode(.notFound) { _ = try await f.monitor.followTimeline("-x:1") }
        #expect(f.stream.count == 0, "a malformed id or an option-like pool never reaches xcslot")
        await expectCode(.notFound) { _ = try await f.monitor.followTimeline("xcode:1") }
        await expectCode(.internalError) { _ = try await f.monitor.followTimeline("xcode:1") }
        await expectCode(.internalError) { _ = try await f.monitor.followTimeline("xcode:1") }
        await expectCode(.internalError) { _ = try await f.monitor.followTimeline("xcode:1") }
        // A child that ends without a line, then one printing only an unknown kind before it ends.
        let ending = Task { try await f.monitor.followTimeline("xcode:1") }
        #expect(await waitFor { f.stream.count == 5 })
        f.stream.end(4)
        await expectCode(.internalError) { _ = try await ending.value }
        let unknown = Task { try await f.monitor.followTimeline("xcode:1") }
        #expect(await waitFor { f.stream.count == 6 })
        f.stream.end(5)
        await expectCode(.internalError) { _ = try await unknown.value }
        f.stream.refuse(1)
        await expectCode(.internalError) { _ = try await f.monitor.followTimeline("xcode:1") }
        #expect((0..<6).allSatisfy { f.stream.started($0).stopped }, "every refused child is stopped")
        #expect(await f.monitor.timelineFollowCount == 0)
    }

    /// A child that dies mid-follow is resumed after the backoff from the last line's cursor: no gap, no repeat.
    @Test func aDeadChildIsResumedFromItsLastCursor() async throws {
        let f = try await Fixture()
        defer { f.rig.temp.remove() }
        let follow = try await f.monitor.followTimeline("xcode:1")
        defer { follow.stop() }
        f.stream.write(0, FakeTimelineStream.delta(["two"], cursor: "1.0.0.0.8"))
        #expect(await follow.next()?.lines == ["two"])
        f.stream.end(0)
        async let next = follow.next()
        await f.clock.waitForSleepers(1)
        #expect(f.stream.count == 1, "waits for the backoff first")
        f.clock.advance(by: SlotMonitor.respawnBackoff[0])
        #expect(await waitFor { f.stream.count == 2 })
        #expect(f.stream.started(1).after == "1.0.0.0.8")
        f.stream.write(1, FakeTimelineStream.delta(["three"], cursor: "1.0.0.0.14"))
        #expect(await next?.lines == ["three"])
        #expect(await f.monitor.timelineFollowCount == 1)
    }

    /// The snapshot's cursor is the resume point when no delta came yet; a resume that finds the timeline pruned ends it.
    @Test func aResumeOfAPrunedTimelineEndsTheFollow() async throws {
        let notFound = try SlotsAPI.line(SlotsQueueError(code: .notFound, message: "gone"))
        let f = try await Fixture([[FakeTimelineStream.snapshot(cursor: "1.2.0.0.3")], [notFound]])
        defer { f.rig.temp.remove() }
        let follow = try await f.monitor.followTimeline("xcode:1")
        f.stream.end(0)
        async let next = follow.next()
        await f.clock.waitForSleepers(1)
        f.clock.advance(by: SlotMonitor.respawnBackoff[0])
        #expect(await next == nil)
        #expect(f.stream.started(1).after == "1.2.0.0.3")
        #expect(await f.monitor.timelineFollowCount == 0)
    }

    /// Starts that fail (or end without a line) back off longer each time; after `maxRestarts` in a row it gives up.
    @Test func restartsWithoutALineGiveUp() async throws {
        let f = try await Fixture()
        defer { f.rig.temp.remove() }
        let follow = try await f.monitor.followTimeline("xcode:1")
        f.stream.refuse(1)
        f.stream.end(0)
        let next = Task { await follow.next() }
        for attempt in 0..<SlotTimelineFollow.maxRestarts {
            await f.clock.waitForSleepers(1)
            f.clock.advance(by: SlotMonitor.respawnBackoff[attempt])
            // The first restart is refused; the later ones start and exit without a line.
            if attempt > 0 {
                #expect(await waitFor { f.stream.count == attempt + 1 })
                f.stream.end(attempt)
            }
        }
        #expect(await next.value == nil)
        #expect(f.stream.count == SlotTimelineFollow.maxRestarts, "the first child plus the two restarts that started")
        #expect(await f.monitor.timelineFollowCount == 0)
    }

    @Test func stopEndsAWaitingNextAndTheChild() async throws {
        let f = try await Fixture()
        defer { f.rig.temp.remove() }
        let follow = try await f.monitor.followTimeline("xcode:1")
        async let waiting = follow.next()
        #expect(await f.monitor.timelineFollowCount == 1)
        follow.stop()
        #expect(await waiting == nil)
        #expect(f.stream.started(0).stopped)
        #expect(await f.monitor.timelineFollowCount == 0)
        follow.stop()
    }

    @Test func aStopDuringTheBackoffStartsNoChild() async throws {
        let f = try await Fixture()
        defer { f.rig.temp.remove() }
        let follow = try await f.monitor.followTimeline("xcode:1")
        f.stream.end(0)
        let next = Task { await follow.next() }
        await f.clock.waitForSleepers(1)
        follow.stop()
        f.clock.advance(by: SlotMonitor.respawnBackoff[0])
        #expect(await next.value == nil)
        #expect(f.stream.count == 1)
    }

    @Test func shutdownStopsEveryFollowAndRefusesNewOnes() async throws {
        let f = try await Fixture()
        defer { f.rig.temp.remove() }
        let follow = try await f.monitor.followTimeline("xcode:1")
        await f.monitor.shutdown()
        #expect(await follow.next() == nil)
        #expect(f.stream.started(0).stopped)
        #expect(await f.monitor.timelineFollowCount == 0)
        await expectCode(.internalError) { _ = try await f.monitor.followTimeline("xcode:1") }
    }

    @Test func timelinesAreXcslotsListMappedToSessions() async throws {
        let f = try await Fixture()
        defer { f.rig.temp.remove() }
        let list = SlotsTimelines(timelines: [
            .init(jobID: "xcode:4", pool: "xcode", label: "nested", worktree: f.rig.projectPath + "/sub", ended: false),
            .init(jobID: "xcode:3", pool: "xcode", label: "wt", worktree: f.rig.worktreePath, ended: false),
            .init(jobID: "xcode:1", pool: "xcode", label: "elsewhere", command: "swift test", worktree: "/elsewhere",
                  endedAt: FakeTimelineStream.at, ended: true, exit: 1),
        ])
        f.control.answer("timelines", with: try SlotsAPI.line(list))
        let all = try await f.monitor.timelines()
        #expect(f.control.requests == [.timelines])
        #expect(all.map(\.jobID) == ["xcode:4", "xcode:3", "xcode:1"], "xcslot's order")
        #expect(all.map(\.sessionID) == [f.rig.home.id, f.rig.worktree.id, nil])
        #expect(all[2].ended && all[2].exit == 1 && all[2].endedAt == FakeTimelineStream.at && all[2].command == "swift test")
        for broken in [nil, "garbage", #"{"api":2,"kind":"timelines"}"#, #"{"api":1,"kind":"error","code":"failed","message":"m"}"#] {
            f.control.answer("timelines", with: broken)
            await expectCode(.internalError) { _ = try await f.monitor.timelines() }
        }
    }

    /// Lines it can't use are no progress: a child that prints only those and dies still counts toward `maxRestarts`.
    @Test func unusableLinesDoNotResetTheRestarts() async throws {
        let f = try await Fixture([[FakeTimelineStream.snapshot()], ["garbage"], ["garbage"], ["garbage"]])
        defer { f.rig.temp.remove() }
        let follow = try await f.monitor.followTimeline("xcode:1")
        f.stream.end(0)
        let next = Task { await follow.next() }
        for attempt in 0..<SlotTimelineFollow.maxRestarts {
            await f.clock.waitForSleepers(1)
            f.clock.advance(by: SlotMonitor.respawnBackoff[attempt])
            #expect(await waitFor { f.stream.count == attempt + 2 })
            f.stream.end(attempt + 1)
        }
        #expect(await next.value == nil, "gave up")
        #expect(f.stream.count == SlotTimelineFollow.maxRestarts + 1)
    }

    /// Without a cursor (an older or broken xcslot) nothing can be resumed: an early end ends the follow.
    @Test func aStreamWithoutACursorIsNotResumed() async throws {
        let f = try await Fixture([[FakeTimelineStream.snapshot(cursor: "")]])
        defer { f.rig.temp.remove() }
        let follow = try await f.monitor.followTimeline("xcode:1")
        f.stream.end(0)
        #expect(await follow.next() == nil)
        #expect(f.stream.count == 1, "no restart")
        #expect(await f.monitor.timelineFollowCount == 0)
    }

    /// The client's job id is the one on every answer and push, however xcslot spells it.
    @Test func answersCarryTheRequestedJobID() async throws {
        let f = try await Fixture()
        defer { f.rig.temp.remove() }
        let follow = try await f.monitor.followTimeline("xcode:01")
        defer { follow.stop() }
        #expect(f.stream.started(0).jobID == "xcode:1")
        #expect(follow.snapshot.jobID == "xcode:01")
        f.stream.write(0, FakeTimelineStream.delta(["two"], cursor: "1.0.0.0.4"))
        #expect(await follow.next()?.jobID == "xcode:01")
    }

    /// A trimmed snapshot (xcslot's line cap) says so on the wire.
    @Test func aTrimmedSnapshotSaysSo() async throws {
        let trimmed = try SlotsAPI.line(SlotsTimelineSnapshot(
            jobID: "xcode:1", meta: nil, events: [], samples: [], lines: [], ended: false, cursor: "1.0.0.0.0", trimmed: true))
        let f = try await Fixture([[trimmed]])
        defer { f.rig.temp.remove() }
        let follow = try await f.monitor.followTimeline("xcode:1")
        defer { follow.stop() }
        #expect(follow.snapshot.trimmed == true)
    }

    /// A line it can't use mid-follow (garbage, another version, a kind it doesn't know, a late snapshot) is skipped.
    @Test func unusableLinesMidFollowAreSkipped() async throws {
        let f = try await Fixture()
        defer { f.rig.temp.remove() }
        let follow = try await f.monitor.followTimeline("xcode:1")
        defer { follow.stop() }
        for line in ["garbage", #"{"api":2,"kind":"delta"}"#, #"{"api":1,"kind":"later"}"#, FakeTimelineStream.snapshot()] {
            f.stream.write(0, line)
        }
        f.stream.write(0, FakeTimelineStream.delta(["kept"], cursor: "1.0.0.0.5"))
        #expect(await follow.next()?.lines == ["kept"])
    }

    /// The bundled binary's lines and end reach the follow (`/bin/echo` prints the arguments it was given).
    @Test func theBundledStreamRunsFollowWithItsArguments() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let child = try XcslotTimelineStream(binary: URL(fileURLWithPath: "/bin/echo"))
            .follow(jobID: "vm:2", after: "1.0.0.0.4", store: rig.store, environment: [:])
        var lines: [String] = []
        for await line in child.lines { lines.append(line) }
        #expect(lines == ["follow vm:2 --json --api 1 --after 1.0.0.0.4"])
        #expect(await waitFor { child.ended() == "status(0)" })
        child.stop()
        #expect(XcslotTimelineStream.arguments(jobID: "xcode:1", after: nil) == ["follow", "xcode:1", "--json", "--api", "1"])
        #expect(XcslotTimelineStream.arguments(jobID: "vm:2", after: "1.0.0.0.4")
            == ["follow", "vm:2", "--json", "--api", "1", "--after", "1.0.0.0.4"])
        #expect(SlotQueueRequest.timelines.arguments == ["timelines", "--json", "--api", "1"])
    }

    /// Without a bundled xcslot: the same lines in process, from the store's `live/`.
    @Test func theInProcessStreamFollowsTheStoresTimeline() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let monitor = SlotMonitor(store: rig.store, sessions: rig.state, pollInterval: .milliseconds(20))
        await expectCode(.notFound) { _ = try await monitor.followTimeline("xcode:1") }
        var writer = try TimelineStore(root: rig.store.root).create(meta: TimelineMeta(
            pool: "xcode", seq: 1, pid: 4242, label: "l", command: "c", project: "p", worktree: rig.worktreePath, weight: 1, maxRun: nil,
            maxIdle: nil, startedAt: nil, enqueuedAt: FakeTimelineStream.at, parent: nil
        ))
        try writer.append(lines: ["a"])
        let follow = try await monitor.followTimeline("xcode:1")
        #expect(follow.snapshot.lines == ["a"] && follow.snapshot.meta?.label == "l")
        writer.close()  // the writer dies: the poll ends the timeline without an exit
        let end = try #require(await follow.next())
        #expect(end.ended == true && end.exit == nil)
        let list = try await monitor.timelines()
        #expect(list.map(\.jobID) == ["xcode:1"] && list.first?.sessionID == rig.worktree.id)
    }
}
