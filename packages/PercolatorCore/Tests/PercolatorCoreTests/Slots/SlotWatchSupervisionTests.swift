import Foundation
import PercolatorProtocol
import SlotsClient
import Synchronization
import Testing
@testable import PercolatorCore

/// A scripted `xcslot watch`: each `start` opens a stream the test writes lines to and ends.
final class FakeSlotWatch: SlotStatusWatching {
    struct Started {
        let continuation: AsyncStream<String>.Continuation
        var stopped = false
        let environment: [String: String]
    }

    struct Refused: Error {}

    private let state = Mutex<(started: [Started], refuse: Int)>(([], 0))

    func start(environment: [String: String]) throws -> SlotWatchChild {
        let (lines, continuation) = AsyncStream.makeStream(of: String.self)
        let index = try state.withLock { state -> Int in
            if state.refuse > 0 {
                state.refuse -= 1
                throw Refused()
            }
            state.started.append(Started(continuation: continuation, environment: environment))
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
    func stopped(_ index: Int) -> Bool { state.withLock { $0.started[index].stopped } }
    func refuse(_ starts: Int) { state.withLock { $0.refuse = starts } }
    func write(_ index: Int, _ line: String) { _ = state.withLock { $0.started[index].continuation }.yield(line) }
    /// The watch exits.
    func end(_ index: Int) { state.withLock { $0.started[index].continuation }.finish() }

    static func line(_ jobs: [(seq: UInt64, worktree: String)], budget: Int = 2) -> String {
        let waiting = jobs.enumerated().map { index, job in
            SlotsStatus.Job(
                seq: job.seq, pid: 4242, pool: "xcode", weight: 1, project: "snout", worktree: job.worktree, label: "build",
                command: "xcodebuild", enqueuedAt: Date(timeIntervalSince1970: 1_000), position: index + 1
            )
        }
        return try! SlotsAPI.line(SlotsStatus(pools: [SlotsStatus.Pool(name: "xcode", budget: budget, used: 0, running: [], waiting: waiting)]))
    }
}

/// `SlotMonitor` over a fake `watch` stream (no executables): first-line wait, pushes, respawn with backoff, stop.
@Suite(.serialized, .timeLimit(.minutes(1))) struct SlotWatchSupervisionTests {
    struct Fixture {
        let rig: SlotRig
        let watch = FakeSlotWatch()
        let clock = ManualClock()
        let monitor: SlotMonitor

        init() async throws {
            rig = try await SlotRig.make()
            // No re-map tick: only the backoff sleeps on the clock.
            monitor = SlotMonitor(store: rig.store, sessions: rig.state, pollInterval: TestTiming.beyondTheTimeLimit, clock: clock, watch: watch)
        }
    }

    @Test func subscribeAnswersWithTheFirstLineMappedThenPushesEachLine() async throws {
        let f = try await Fixture()
        defer { f.rig.temp.remove() }
        let subscribing = Task { await f.monitor.subscribe() }
        #expect(await waitFor { f.watch.count == 1 })
        #expect(await staysFalse(for: .milliseconds(100)) { await f.monitor.joiningCount == 0 }, "answers only after the first line")
        f.watch.write(0, FakeSlotWatch.line([(7, f.rig.worktreePath + "/App")]))
        let (snapshot, events) = await subscribing.value
        #expect(snapshot.jobs.map(\.id) == ["xcode:7"] && snapshot.jobs.first?.sessionID == f.rig.worktree.id)
        #expect(snapshot.jobs.first?.position == 1 && snapshot.revision == 1)
        let (pushes, task) = SlotRig.collect(events)
        defer { task.cancel() }
        f.watch.write(0, FakeSlotWatch.line([(7, f.rig.worktreePath), (8, f.rig.projectPath)]))
        #expect(await waitFor { await pushes.last?.jobs.map(\.sessionID) == [f.rig.worktree.id, f.rig.home.id] })
        // The same content again pushes nothing; a second subscriber is answered from the running watch.
        f.watch.write(0, FakeSlotWatch.line([(7, f.rig.worktreePath), (8, f.rig.projectPath)]))
        let (second, _) = await f.monitor.subscribe()
        #expect(second.jobs.count == 2 && f.watch.count == 1)
        #expect(await pushes.items.count == 1)
        await f.monitor.shutdown()
        #expect(f.watch.stopped(0))
    }

    @Test func aTerminalsJobIsMarkedEvenWhenNoAgentStreamedACall() async throws {
        // #1110: the agent (100) runs but streamed no command call; the job (4242) runs under a terminal's shell (300).
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let watch = FakeSlotWatch()
        let tree = ProcessTree(parent: [100: 1, 300: 1, 4242: 300])
        let monitor = SlotMonitor(
            store: rig.store, sessions: rig.state, pollInterval: TestTiming.beyondTheTimeLimit, clock: ManualClock(), watch: watch,
            calls: { [AgentCommandCalls(processID: 100, calls: [])] }, processTree: { [tree] in tree })
        let subscribing = Task { await monitor.subscribe() }
        #expect(await waitFor { watch.count == 1 })
        watch.write(0, FakeSlotWatch.line([(7, rig.worktreePath)]))
        let (snapshot, _) = await subscribing.value
        #expect(snapshot.jobs.map(\.outsideAgents) == [true])
        #expect(snapshot.jobs.map(\.toolUseID) == [nil])
        await monitor.shutdown()
    }

    @Test func eachJobIsMatchedToTheAgentCallWhoseShellRunsIt() async throws {
        // #1101: the job's pid (4242) runs under a shell (200) the agent (100) started right after call A.
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let watch = FakeSlotWatch()
        let seen = Date(timeIntervalSince1970: 5_000)
        var tree = ProcessTree(parent: [100: 1, 200: 100, 4242: 200])
        tree.started = [200: seen.addingTimeInterval(0.05), 4242: seen.addingTimeInterval(1)]
        let monitor = SlotMonitor(
            store: rig.store, sessions: rig.state, pollInterval: TestTiming.beyondTheTimeLimit, clock: ManualClock(), watch: watch,
            calls: { [AgentCommandCalls(processID: 100, calls: [CommandCall(toolUseID: "toolu_A", seenAt: seen)])] },
            processTree: { [tree] in tree })
        let subscribing = Task { await monitor.subscribe() }
        #expect(await waitFor { watch.count == 1 })
        watch.write(0, FakeSlotWatch.line([(7, rig.worktreePath)]))
        let (snapshot, _) = await subscribing.value
        #expect(snapshot.jobs.map(\.toolUseID) == ["toolu_A"])
        await monitor.shutdown()
    }

    @Test func aWatchThatEndsIsRespawnedWithBackoffKeepingItsLastQueue() async throws {
        let f = try await Fixture()
        defer { f.rig.temp.remove() }
        let subscribing = Task { await f.monitor.subscribe() }
        #expect(await waitFor { f.watch.count == 1 })
        f.watch.write(0, FakeSlotWatch.line([(1, "/w")]))
        let (snapshot, events) = await subscribing.value
        #expect(snapshot.jobs.count == 1)
        let (pushes, task) = SlotRig.collect(events)
        defer { task.cancel() }

        f.watch.end(0)
        await f.clock.waitForSleepers(2)  // the re-map tick and the backoff
        f.clock.advance(by: .milliseconds(499))
        #expect(await staysFalse(for: .milliseconds(50)) { f.watch.count > 1 })
        f.clock.advance(by: .milliseconds(1))
        #expect(await waitFor { f.watch.count == 2 })
        #expect(await pushes.items.isEmpty, "the last queue stays until the new watch prints")

        // One that ends without a line: nothing current, the queue reads empty; the next wait is longer.
        f.watch.end(1)
        #expect(await waitFor { await pushes.last?.jobs.isEmpty == true })
        await f.clock.waitForSleepers(2)  // the re-map tick and the backoff
        f.clock.advance(by: .milliseconds(999))
        #expect(await staysFalse(for: .milliseconds(50)) { f.watch.count > 2 })
        f.clock.advance(by: .milliseconds(1))
        #expect(await waitFor { f.watch.count == 3 })
        f.watch.write(2, FakeSlotWatch.line([(2, "/w")]))
        #expect(await waitFor { await pushes.last?.jobs.map(\.id) == ["xcode:2"] })
        await f.monitor.shutdown()
    }

    @Test func aWatchThatCantStartAnswersEmptyAndIsRetried() async throws {
        let f = try await Fixture()
        defer { f.rig.temp.remove() }
        f.watch.refuse(1)
        let (snapshot, events) = await f.monitor.subscribe()
        defer { _ = events }
        #expect(snapshot.jobs.isEmpty && snapshot.pools.isEmpty)
        #expect(await f.monitor.unusableReports == 1)
        await f.clock.waitForSleepers(2)  // the re-map tick and the backoff
        f.clock.advance(by: .milliseconds(500))
        #expect(await waitFor { f.watch.count == 1 })
        await f.monitor.shutdown()
    }

    @Test func theLastSubscriberLeavingStopsTheWatchAndItsLaterLinesGoNowhere() async throws {
        let f = try await Fixture()
        defer { f.rig.temp.remove() }
        let subscribing = Task { await f.monitor.subscribe() }
        #expect(await waitFor { f.watch.count == 1 })
        f.watch.write(0, FakeSlotWatch.line([]))
        let (_, events) = await subscribing.value
        let (pushes, task) = SlotRig.collect(events)
        task.cancel()
        #expect(await waitFor { await f.monitor.subscriberCount() == 0 })
        #expect(await waitFor { f.watch.stopped(0) })
        #expect(await !f.monitor.isWatching)
        f.watch.write(0, FakeSlotWatch.line([(1, "/w")]))
        #expect(await pushes.items.isEmpty)
        // A new subscriber starts a new watch and waits for its first line, not the stopped one's.
        let again = Task { await f.monitor.subscribe() }
        #expect(await waitFor { f.watch.count == 2 })
        f.watch.write(1, FakeSlotWatch.line([(3, "/w")]))
        #expect(await again.value.snapshot.jobs.map(\.id) == ["xcode:3"])
        await f.monitor.shutdown()
        #expect(f.watch.stopped(1))
    }

    /// #615: the last subscriber leaving while another `subscribe` still waits for a (respawned) watch's first line
    /// keeps the watch, and the joining one is answered from that line.
    @Test func theLastSubscriberLeavingWhileAnotherWaitsKeepsTheWatch() async throws {
        let f = try await Fixture()
        defer { f.rig.temp.remove() }
        let first = Task { await f.monitor.subscribe() }
        #expect(await waitFor { f.watch.count == 1 })
        f.watch.write(0, FakeSlotWatch.line([]))
        let (_, leaving) = SlotRig.collect(await first.value.events)
        f.watch.end(0)
        await f.clock.waitForSleepers(2)  // the re-map tick and the backoff
        f.clock.advance(by: .milliseconds(500))
        #expect(await waitFor { f.watch.count == 2 })
        let joined = Task { await f.monitor.subscribe() }
        #expect(await waitFor { await f.monitor.joiningCount == 1 })
        leaving.cancel()
        #expect(await waitFor { await f.monitor.subscriberCount() == 0 })
        #expect(await f.monitor.isWatching && !f.watch.stopped(1))
        f.watch.write(1, FakeSlotWatch.line([(4, "/w")]))
        let (snapshot, events) = await joined.value
        #expect(snapshot.jobs.map(\.id) == ["xcode:4"])
        let (later, task) = SlotRig.collect(events)
        defer { task.cancel() }
        f.watch.write(1, FakeSlotWatch.line([(5, "/w")]))
        #expect(await waitFor { await later.last?.jobs.map(\.id) == ["xcode:5"] })
        await f.monitor.shutdown()
    }

    /// A shutdown while a `subscribe` waits for the first line: that call ends with a finished stream, registers nothing
    /// and leaves no watch behind.
    @Test func aShutdownWhileSubscribingEndsThatStreamAndStopsTheWatch() async throws {
        let f = try await Fixture()
        defer { f.rig.temp.remove() }
        let subscribing = Task { await f.monitor.subscribe() }
        #expect(await waitFor { f.watch.count == 1 })
        await f.monitor.shutdown()
        let (_, events) = await subscribing.value
        var ended = true
        for await _ in events { ended = false }
        #expect(ended, "the stream was finished without an element")
        #expect(await f.monitor.subscriberCount() == 0)
        #expect(await f.monitor.joiningCount == 0)
        #expect(await !f.monitor.isWatching)
        #expect(f.watch.stopped(0))
    }

    /// A screen run goes to `onScreenRun`; it says nothing about the queue, and a stopped watch's are ignored.
    @Test func screenRunLinesGoToTheirSinkAndLeaveTheQueue() async throws {
        let f = try await Fixture()
        defer { f.rig.temp.remove() }
        let runs = Mutex<[Date]>([])
        await f.monitor.onScreenRun { date in runs.withLock { $0.append(date) } }
        let line = #"{"api":1,"kind":"screenRun","at":"2027-01-15T08:00:00Z"}"#
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let subscribing = Task { await f.monitor.subscribe() }
        #expect(await waitFor { f.watch.count == 1 })
        f.watch.write(0, line)
        #expect(await waitFor { runs.withLock { $0 } == [date] })
        #expect(await staysFalse(for: .milliseconds(50)) { await f.monitor.joiningCount == 0 }, "not the first queue line")
        f.watch.write(0, FakeSlotWatch.line([(1, "/w")]))
        let (snapshot, events) = await subscribing.value
        #expect(snapshot.jobs.count == 1)
        let (pushes, task) = SlotRig.collect(events)
        f.watch.write(0, line)
        #expect(await waitFor { runs.withLock { $0.count } == 2 }, "the sink dedupes")
        #expect(await pushes.items.isEmpty)
        #expect(await f.monitor.unusableReports == 0)
        task.cancel()
        #expect(await waitFor { f.watch.stopped(0) })
        f.watch.write(0, line)
        // A new watch reports the run on record again.
        let again = Task { await f.monitor.subscribe() }
        #expect(await waitFor { f.watch.count == 2 })
        f.watch.write(1, FakeSlotWatch.line([]))
        f.watch.write(1, line)
        _ = await again.value
        #expect(await waitFor { runs.withLock { $0.count } == 3 })
        await f.monitor.shutdown()
    }

    @Test(arguments: [
        #"{"api":1,"kind":"unavailable","reason":"pools: Permission denied"}"#, "garbage", #"{"api":2,"kind":"status","pools":[]}"#,
    ])
    func anUnusableLineReadsAsAnEmptyQueueLoggedOnce(line: String) async throws {
        let f = try await Fixture()
        defer { f.rig.temp.remove() }
        let subscribing = Task { await f.monitor.subscribe() }
        #expect(await waitFor { f.watch.count == 1 })
        f.watch.write(0, FakeSlotWatch.line([(1, "/w")]))
        let (snapshot, events) = await subscribing.value
        #expect(snapshot.jobs.count == 1)
        let (pushes, task) = SlotRig.collect(events)
        defer { task.cancel() }
        f.watch.write(0, line)
        f.watch.write(0, line)
        #expect(await waitFor { await pushes.last?.jobs.isEmpty == true }, "nothing current: never the last queue frozen")
        #expect(await waitFor { await f.monitor.unusableReports == 1 })
        // A newer kind is skipped; a status line reads again (and re-arms the log).
        f.watch.write(0, #"{"api":1,"kind":"screenRun"}"#)
        f.watch.write(0, FakeSlotWatch.line([(2, "/w")]))
        #expect(await waitFor { await pushes.last?.jobs.map(\.id) == ["xcode:2"] })
        #expect(await f.monitor.unusableReports == 1)
        await f.monitor.shutdown()
    }

    @Test func aMissingBinaryRefusesToStart() {
        #expect(throws: XcslotMissing.self) { try XcslotStatusWatch(binary: nil).start(environment: [:]) }
        #expect(throws: XcslotMissing.self) { try XcslotTimelineStream(binary: nil).follow(jobID: "xcode:1", after: nil, environment: [:]) }
    }

    /// The process path end to end: a script standing in for `xcslot watch` (one shared executable, `FakeExecutable`).
    @Test func theBundledWatchRunsXcslotAndStopsIt() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let script = temp.url.appending(path: "xcslot")
        try FakeExecutable.install(#"""
            #!/bin/sh
            [ "$1 $2 $3 $4" = "watch --json --api 1" ] || exit 64
            printf '%s\n' "{\"api\":1,\"kind\":\"status\",\"pools\":[{\"name\":\"$XCSLOT_HOME\",\"budget\":1,\"running\":[],\"waiting\":[]}]}"
            exec sleep 30
            """#, at: script)
        let home = temp.url.appending(path: "home").path
        let child = try XcslotStatusWatch(binary: script).start(
            environment: CoverageEnvironment.adding(to: ["PATH": "/usr/bin:/bin", "XCSLOT_HOME": home]))
        var lines = child.lines.makeAsyncIterator()
        let first = try #require(await lines.next())
        guard case .status(let status) = SlotsWatchLine.decode(first) else { Issue.record("expected status: \(first)"); return }
        #expect(status.pools.map(\.name) == [home])
        child.stop()
        #expect(await lines.next() == nil)
        #expect(child.ended().contains("signal(15)"))
    }
}
