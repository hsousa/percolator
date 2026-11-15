import Darwin
import Foundation
import PercolatorProtocol
import Slots
import Testing
@testable import PercolatorCore

/// `SlotMonitor.followTimeline` / `timelines` over timelines written by the real `TimelineWriter` (#706, ADR 0013).
@Suite(.timeLimit(.minutes(1))) struct SlotTimelineMonitorTests {
    static let at = Date(timeIntervalSince1970: 5_000)

    static func meta(seq: UInt64, worktree: String, enqueuedAt: Date = at, pid: Int32 = 4242) -> TimelineMeta {
        TimelineMeta(
            pool: "xcode", seq: seq, pid: pid, label: "test \(seq)", command: "swift test", project: "snout", worktree: worktree,
            weight: 1, maxRun: nil, maxIdle: nil, startedAt: enqueuedAt, enqueuedAt: enqueuedAt, parent: nil
        )
    }

    private func writer(_ rig: SlotRig, seq: UInt64 = 1, segmentBytes: Int = Timeline.segmentBytes, enqueuedAt: Date = at) throws -> TimelineWriter {
        try TimelineStore(root: rig.store.root).create(meta: Self.meta(seq: seq, worktree: rig.worktreePath, enqueuedAt: enqueuedAt), segmentBytes: segmentBytes)
    }

    private func monitor(_ rig: SlotRig, clock: ManualClock = ManualClock(), poll: Duration = .milliseconds(100)) -> SlotMonitor {
        SlotMonitor(store: rig.store, sessions: rig.state, pollInterval: poll, clock: clock)
    }

    @Test func snapshotHoldsMetaEventsSamplesAndTheLast500Lines() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        var writer = try writer(rig)
        defer { writer.close() }
        try writer.append(events: [TimelineEvent(at: Self.at, kind: .queued), TimelineEvent(at: Self.at, kind: .admitted, output: .captured)])
        try writer.append(samples: [TimelineSample(at: Self.at, cpuPercent: 120, footprintBytes: 2048, processes: 3)])
        try writer.append(lines: (1...600).map { "line \($0)" })
        let monitor = monitor(rig)
        let follow = try await monitor.followTimeline("xcode:1")
        defer { follow.stop() }
        let snapshot = follow.snapshot
        #expect(snapshot.jobID == "xcode:1")
        #expect(snapshot.meta?.label == "test 1")
        #expect(snapshot.meta?.worktree == rig.worktreePath)
        #expect(snapshot.events.map(\.kind) == ["queued", "admitted"])
        #expect(snapshot.events.last?.output == "captured")
        #expect(snapshot.samples == [SlotTimelineSample(at: Self.at, cpuPercent: 120, footprintBytes: 2048, processes: 3)])
        #expect(snapshot.lines.count == 500)
        #expect(snapshot.lines.first == "line 101")
        #expect(snapshot.lines.last == "line 600")
        #expect(!snapshot.ended)
        #expect(snapshot.exit == nil)
        #expect(await monitor.timelineFollowCount == 1)
    }

    @Test func deltasCarryWhatWasAppendedInOrderThenTheEnd() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        var writer = try writer(rig)
        defer { writer.close() }
        let clock = ManualClock()
        let monitor = monitor(rig, clock: clock)
        let follow = try await monitor.followTimeline("xcode:1")
        try writer.append(events: [TimelineEvent(at: Self.at, kind: .admitted)])
        try writer.append(lines: ["a", "b"])
        var collected = SlotTimelineDelta(jobID: "xcode:1", followID: 0)
        var paced = false
        while collected.lines.count < 2 || collected.events.isEmpty {
            let delta = try #require(await next(follow, clock, paced: paced))
            paced = true
            collected.events += delta.events
            collected.lines += delta.lines
            #expect(delta.ended == nil)
        }
        #expect(collected.events.map(\.kind) == ["admitted"])
        #expect(collected.lines == ["a", "b"])
        try writer.append(events: [TimelineEvent(at: Self.at, kind: .exit, exit: 2, seconds: 1)])
        let last = try #require(await next(follow, clock, paced: true))
        #expect(last.ended == true)
        #expect(last.exit == 2)
        #expect(await follow.next() == nil, "nothing follows the end")
        #expect(await monitor.timelineFollowCount == 0, "the watch stops at the end")
    }

    @Test func changesDuringTheBatchIntervalCoalesceIntoOneDelta() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        var writer = try writer(rig)
        defer { writer.close() }
        let clock = ManualClock()
        let monitor = monitor(rig, clock: clock)
        let follow = try await monitor.followTimeline("xcode:1")
        defer { follow.stop() }
        try writer.append(lines: ["first"])
        #expect(try #require(await follow.next()).lines == ["first"])
        async let pending = follow.next()
        await clock.waitForSleepers(1)
        #expect(clock.sleeperCount == 1, "paced: the next read waits for the batch interval")
        try writer.append(lines: ["second"])
        try writer.append(samples: [TimelineSample(at: Self.at, cpuPercent: 1, footprintBytes: 1, processes: 1)])
        try writer.append(lines: ["third"])
        clock.advance(by: SlotMonitor.timelineBatch)
        let delta = try #require(await pending)
        #expect(delta.lines == ["second", "third"])
        #expect(delta.samples.count == 1)
    }

    @Test func aRotationThatDropsUnreadLinesIsReportedSkipped() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        var writer = try writer(rig, segmentBytes: 12)
        defer { writer.close() }
        try writer.append(lines: ["l1", "l2"])
        let clock = ManualClock()
        let monitor = monitor(rig, clock: clock)
        let follow = try await monitor.followTimeline("xcode:1")
        defer { follow.stop() }
        #expect(follow.snapshot.lines == ["l1", "l2"])
        // Rotates past the segment the follow points into before it reads again.
        try writer.append(lines: ["long line 3", "long line 4", "long line 5"])
        var delta = try #require(await follow.next())
        while delta.skipped != true { delta = try #require(await next(follow, clock, paced: true)) }
        #expect(delta.lines.last == "long line 5")
    }

    @Test func stopEndsTheWatchAndAWaitingNext() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        var writer = try writer(rig)
        defer { writer.close() }
        let monitor = monitor(rig)
        let follow = try await monitor.followTimeline("xcode:1")
        async let waiting = follow.next()
        #expect(await monitor.timelineFollowCount == 1)
        follow.stop()
        #expect(await waiting == nil)
        #expect(await monitor.timelineFollowCount == 0)
        follow.stop()
    }

    @Test func shutdownStopsEveryFollowAndRefusesNewOnes() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        var writer = try writer(rig)
        defer { writer.close() }
        let monitor = monitor(rig)
        let follow = try await monitor.followTimeline("xcode:1")
        await monitor.shutdown()
        #expect(await follow.next() == nil)
        #expect(await monitor.timelineFollowCount == 0)
        await expectCode(.internalError) { _ = try await monitor.followTimeline("xcode:1") }
    }

    @Test func malformedIdsAndMissingTimelinesAreRefused() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let monitor = monitor(rig)
        await expectCode(.invalidRequest) { _ = try await monitor.followTimeline("xcode") }
        await expectCode(.invalidRequest) { _ = try await monitor.followTimeline("xcode:x") }
        // No `live/` at all (an older xcslot), then a dir for another job only.
        await expectCode(.notFound) { _ = try await monitor.followTimeline("xcode:1") }
        var other = try writer(rig, seq: 2)
        other.close()
        await expectCode(.notFound) { _ = try await monitor.followTimeline("xcode:1") }
        await expectCode(.notFound) { _ = try await monitor.followTimeline("vm:2") }
        #expect(await monitor.timelineFollowCount == 0)
    }

    @Test func aWriterGoneWithoutAnExitEndsTheTimelineWithoutOne() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        // Already gone when followed.
        var crashed = try writer(rig, seq: 1)
        try crashed.append(events: [TimelineEvent(at: Self.at, kind: .admitted)])
        crashed.close()
        let monitor = monitor(rig)
        let gone = try await monitor.followTimeline("xcode:1")
        #expect(gone.snapshot.ended)
        #expect(gone.snapshot.exit == nil)
        #expect(await gone.next() == nil)
        // Gone while followed: the poll notices the free lock.
        var live = try writer(rig, seq: 2)
        let follow = try await monitor.followTimeline("xcode:2")
        #expect(!follow.snapshot.ended)
        live.close()
        let end = try #require(await follow.next())
        #expect(end.ended == true)
        #expect(end.exit == nil)
        #expect(await monitor.timelineFollowCount == 0)
    }

    @Test func yieldedAndUnqueuedEndTheTicket() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        var yielded = try writer(rig, seq: 1)
        defer { yielded.close() }
        try yielded.append(events: [TimelineEvent(at: Self.at, kind: .yielded, message: "yield")])
        var unqueued = try writer(rig, seq: 2)
        defer { unqueued.close() }
        try unqueued.append(events: [TimelineEvent(at: Self.at, kind: .unqueued, message: "queue failed")])
        let monitor = monitor(rig)
        for job in ["xcode:1", "xcode:2"] {
            let follow = try await monitor.followTimeline(job)
            #expect(follow.snapshot.ended, "\(job) ended though its writer still holds the lock")
            #expect(follow.snapshot.exit == nil)
        }
    }

    @Test func hostileEntriesInLiveAreIgnoredOrReadAsAbsent() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let live = rig.store.root.appending(path: Timeline.directory, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: live, withIntermediateDirectories: true)
        // A symlinked dir, a plain file and a temp dir named like timelines.
        let elsewhere = rig.temp.url.appending(path: "elsewhere", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: live.appending(path: "xcode-1-10"), withDestinationURL: elsewhere)
        try Data("x".utf8).write(to: live.appending(path: "xcode-2-10"))
        try FileManager.default.createDirectory(at: live.appending(path: ".tmp-xcode-3-10"), withIntermediateDirectories: true)
        // A real dir whose files are a FIFO and garbage.
        let dir = live.appending(path: "xcode-4-10", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        #expect(mkfifo(dir.appending(path: Timeline.eventsFile).path, 0o644) == 0)
        try Data("not json\n{\"at\":1}\n".utf8).write(to: dir.appending(path: Timeline.samplesFile))
        try Data("{".utf8).write(to: dir.appending(path: Timeline.metaFile))
        let monitor = monitor(rig)
        for job in ["xcode:1", "xcode:2", "xcode:3"] {
            await expectCode(.notFound) { _ = try await monitor.followTimeline(job) }
        }
        let follow = try await monitor.followTimeline("xcode:4")
        #expect(follow.snapshot.meta == nil)
        #expect(follow.snapshot.events.isEmpty)
        #expect(follow.snapshot.samples.isEmpty)
        #expect(follow.snapshot.ended, "no .lock: no writer")
        let list = try await monitor.timelines()
        #expect(list.map(\.jobID) == ["xcode:4"])
    }

    @Test func timelinesListsNewestFirstWithSessionsAndEnds() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        var old = try writer(rig, seq: 1, enqueuedAt: Self.at)
        try old.append(events: [TimelineEvent(at: Self.at.addingTimeInterval(9), kind: .exit, exit: 1, seconds: 9)])
        old.close()
        var running = try writer(rig, seq: 3, enqueuedAt: Self.at.addingTimeInterval(20))
        defer { running.close() }
        var crashed = try TimelineStore(root: rig.store.root).create(
            meta: Self.meta(seq: 2, worktree: "/elsewhere", enqueuedAt: Self.at.addingTimeInterval(10))
        )
        crashed.close()
        // A run in a folder inside the project root belongs to its root session.
        var nested = try TimelineStore(root: rig.store.root).create(
            meta: Self.meta(seq: 4, worktree: rig.projectPath + "/sub", enqueuedAt: Self.at.addingTimeInterval(30))
        )
        defer { nested.close() }
        let monitor = monitor(rig)
        let all = try await monitor.timelines()
        #expect(all.first?.jobID == "xcode:4")
        #expect(all.first?.sessionID == rig.home.id)
        let list = Array(all.dropFirst())
        #expect(list.map(\.jobID) == ["xcode:3", "xcode:2", "xcode:1"])
        #expect(list[0].ended == false && list[0].endedAt == nil && list[0].exit == nil)
        #expect(list[0].sessionID == rig.worktree.id)
        #expect(list[1].ended && list[1].exit == nil && list[1].endedAt != nil, "crashed: ended at its last write")
        #expect(list[1].sessionID == nil, "a worktree no session holds")
        #expect(list[2].ended && list[2].exit == 1 && list[2].endedAt == Self.at.addingTimeInterval(9))
        #expect(list[2].label == "test 1")
        #expect(list[2].command == "swift test")
    }

    @Test func aReadStoppedAtItsCapSaysMoreAndTheNextReadContinues() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        var writer = try writer(rig)
        defer { writer.close() }
        let small = SlotTimelineFiles.Cursor(events: 0, samples: 0, output: .init(segment: 0, offset: 0), ending: nil)
        try writer.append(events: [TimelineEvent(at: Self.at, kind: .queued)])
        #expect(!SlotTimelineFiles.delta(writer.dir, jobID: "xcode:1", after: small).more, "read to the end: nothing more")
        let count = try appendPastOneRead(&writer)
        let capped = SlotTimelineFiles.delta(writer.dir, jobID: "xcode:1", after: small)
        #expect(capped.more, "one 4 MiB read per file: the rest waits")
        #expect(capped.delta.events.count < count + 1)
        let rest = SlotTimelineFiles.delta(writer.dir, jobID: "xcode:1", after: capped.cursor)
        #expect(!rest.more)
        #expect(capped.delta.events.count + rest.delta.events.count == count + 1, "every record once, none lost")
        #expect(rest.cursor.events > capped.cursor.events)
    }

    /// A capped read that saw the exit is not the end while records remain; the read that finishes them is, with the exit.
    @Test func anExitSeenByACappedReadEndsTheTimelineOnceTheRestIsRead() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        var writer = try writer(rig)
        defer { writer.close() }
        try writer.append(events: [TimelineEvent(at: Self.at, kind: .exit, exit: 6, seconds: 1)])
        // Samples past one read: the events read sees the exit while samples remain.
        let samples = (0..<70_000).map { TimelineSample(at: Self.at, cpuPercent: Double($0), footprintBytes: 1, processes: 1) }
        try writer.append(samples: samples)
        let start = SlotTimelineFiles.Cursor(events: 0, samples: 0, output: .init(segment: 0, offset: 0), ending: nil)
        let capped = SlotTimelineFiles.delta(writer.dir, jobID: "xcode:1", after: start)
        #expect(capped.more)
        #expect(capped.delta.events.map(\.kind) == ["exit"])
        #expect(capped.delta.ended == nil, "records remain")
        #expect(capped.delta.exit == nil)
        let rest = SlotTimelineFiles.delta(writer.dir, jobID: "xcode:1", after: capped.cursor)
        #expect(!rest.more)
        #expect(rest.delta.events.isEmpty, "the exit was delivered already")
        #expect(capped.delta.samples.count + rest.delta.samples.count == samples.count)
        #expect(rest.delta.ended == true)
        #expect(rest.delta.exit == 6)
    }

    /// 4 fds per follow: the dir, events, samples and the newest segment only; the poll reports only a writer gone free.
    @Test func theWatcherWatchesOnlyGrowingFilesAndPollsOnlyLiveness() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        var writer = try writer(rig, segmentBytes: 8)
        try writer.append(events: [TimelineEvent(at: Self.at, kind: .queued)])
        try writer.append(samples: [TimelineSample(at: Self.at, cpuPercent: 1, footprintBytes: 1, processes: 1)])
        try writer.append(lines: ["seg one", "seg two"]) // rotates: two segments
        let watcher = TimelineWatcher(dir: writer.dir, interval: .seconds(3600)) {}
        defer { watcher.stop() }
        await watcher.armed()
        let names = try FileManager.default.contentsOfDirectory(atPath: writer.dir.path)
        let newest = try #require(names.compactMap(OutputSegments.parseIndex).max())
        let files = [Timeline.eventsFile, Timeline.samplesFile, OutputSegments.fileName(newest)].map { writer.dir.appending(path: $0).path }
        #expect(await watcher.watchedPaths() == Set([writer.dir.path] + files))
        #expect(await watcher.pollNow() == false, "a live writer and nothing new: no change")
        writer.close()
        // A child forked by a parallel test may hold the lock fd until its exec: free eventually.
        #expect(await waitFor { await watcher.pollNow() }, "the writer's lock went free")
        #expect(await watcher.pollNow() == false, "reported once")
    }

    /// A watched file replaced (removed, then written anew) is watched again, as its new file.
    @Test func aReplacedFileIsWatchedAgain() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        var writer = try writer(rig)
        defer { writer.close() }
        try writer.append(samples: [TimelineSample(at: Self.at, cpuPercent: 1, footprintBytes: 1, processes: 1)])
        let changes = SlotCounter()
        let watcher = TimelineWatcher(dir: writer.dir, interval: .seconds(3600)) { changes.increment() }
        defer { watcher.stop() }
        await watcher.armed()
        let samples = writer.dir.appending(path: Timeline.samplesFile)
        #expect(await watcher.watchedPaths().contains(samples.path))
        try FileManager.default.removeItem(at: samples)
        #expect(await waitFor { await !watcher.watchedPaths().contains(samples.path) }, "the removed file's source is dropped")
        try Data("{}\n".utf8).write(to: samples)
        #expect(await waitFor { await watcher.watchedPaths().contains(samples.path) }, "the new file is watched")
        #expect(changes.value > 0)
    }

    /// A dir that can't be listed keeps its sources (no false change on the next readable listing).
    @Test func anUnlistableDirKeepsItsWatch() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        var writer = try writer(rig)
        defer { writer.close() }
        try writer.append(lines: ["x"])
        let watcher = TimelineWatcher(dir: writer.dir, interval: .seconds(3600)) {}
        defer { watcher.stop() }
        await watcher.armed()
        let before = await watcher.watchedPaths()
        #expect(chmod(writer.dir.path, 0o000) == 0)
        #expect(await watcher.pollNow() == false)
        #expect(chmod(writer.dir.path, 0o755) == 0)
        #expect(await watcher.watchedPaths() == before)
        #expect(await watcher.pollNow() == false, "nothing was dropped, so nothing is re-added")
    }

    @Test func summariesAreCappedToTheMostRecentlyModifiedDirs() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        for seq in UInt64(1)...4 {
            var writer = try writer(rig, seq: seq, enqueuedAt: Self.at.addingTimeInterval(Double(seq)))
            writer.close()
        }
        let live = rig.store.root.appending(path: Timeline.directory, directoryHint: .isDirectory)
        // Oldest mtime on the newest enqueue: the cap reads by mtime, the order is by enqueue time.
        var times = [timespec(tv_sec: 1, tv_nsec: 0), timespec(tv_sec: 1, tv_nsec: 0)]
        #expect(utimensat(AT_FDCWD, live.appending(path: "xcode-4-4242").path, &times, AT_SYMLINK_NOFOLLOW) == 0)
        let capped = SlotTimelineFiles.summaries(live: live, limit: 2)
        #expect(capped.map(\.jobID) == ["xcode:3", "xcode:2"])
    }

    /// Appends `wait` events past one 4 MiB read; returns how many.
    private func appendPastOneRead(_ writer: inout TimelineWriter) throws -> Int {
        let padding = String(repeating: "w", count: 1_000)
        let count = TimelineReader.readLimit / 1_000 + 200
        try writer.append(events: (0..<count).map { TimelineEvent(at: Self.at, kind: .wait, message: "\($0) \(padding)") })
        return count
    }

    /// The next delta; `paced` (a delta was just returned): advances `clock` past the batch interval it sleeps first.
    private func next(_ follow: SlotTimelineFollow, _ clock: ManualClock, paced: Bool) async -> SlotTimelineDelta? {
        guard paced else { return await follow.next() }
        async let pending = follow.next()
        await clock.waitForSleepers(1)
        clock.advance(by: SlotMonitor.timelineBatch)
        return await pending
    }
}
