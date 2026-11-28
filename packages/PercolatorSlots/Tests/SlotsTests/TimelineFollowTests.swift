import Darwin
import Foundation
@testable import Slots
import SlotsClient
import Testing

/// `TimelineFollow` / `TimelineRead` (ADR 0013, #1059): `xcslot follow`'s and `timelines`' engine over timelines written
/// by the real `TimelineWriter`.
@Suite(.timeLimit(.minutes(1))) struct TimelineFollowTests {
    static let at = Date(timeIntervalSince1970: 5_000)
    let temp = TempRoot()

    var live: URL { temp.url.appending(path: Timeline.directory, directoryHint: .isDirectory) }

    static func meta(seq: UInt64, worktree: String = "/w/main", enqueuedAt: Date = at, pid: Int32 = 4242) -> TimelineMeta {
        TimelineMeta(
            pool: "xcode", seq: seq, pid: pid, label: "test \(seq)", command: "swift test", project: "snout", worktree: worktree,
            weight: 1, maxRun: nil, maxIdle: nil, startedAt: enqueuedAt, enqueuedAt: enqueuedAt, parent: nil
        )
    }

    private func writer(
        seq: UInt64 = 1, worktree: String = "/w/main", segmentBytes: Int = Timeline.segmentBytes, enqueuedAt: Date = at
    ) throws -> TimelineWriter {
        try TimelineStore(root: temp.url).create(meta: Self.meta(seq: seq, worktree: worktree, enqueuedAt: enqueuedAt), segmentBytes: segmentBytes)
    }

    private func follow(
        _ seq: UInt64 = 1, after: TimelineCursor? = nil, clock: ManualClock = ManualClock(), poll: Duration = .milliseconds(100)
    ) async throws -> TimelineFollow {
        let dir = try #require(TimelineRead.find(live: live, pool: "xcode", seq: seq))
        return await TimelineFollow.start(dir: dir, jobID: "xcode:\(seq)", after: after, pollInterval: poll, clock: clock)
    }

    @Test func snapshotHoldsMetaEventsSamplesAndTheLast500Lines() async throws {
        var writer = try writer()
        defer { writer.close() }
        try writer.append(events: [TimelineEvent(at: Self.at, kind: .queued), TimelineEvent(at: Self.at, kind: .admitted, output: .captured)])
        try writer.append(samples: [TimelineSample(at: Self.at, cpuPercent: 120, footprintBytes: 2048, processes: 3)])
        try writer.append(lines: (1...600).map { "line \($0)" })
        let follow = try await follow()
        defer { follow.stop() }
        let snapshot = try #require(follow.snapshot)
        #expect(snapshot.api == 1 && snapshot.jobID == "xcode:1")
        #expect(snapshot.meta?.label == "test 1")
        #expect(snapshot.meta?.worktree == "/w/main")
        #expect(snapshot.events.map(\.kind) == ["queued", "admitted"])
        #expect(snapshot.events.last?.output == "captured")
        #expect(snapshot.samples == [SlotsTimelineSample(at: Self.at, cpuPercent: 120, footprintBytes: 2048, processes: 3)])
        #expect(snapshot.lines.count == 500)
        #expect(snapshot.lines.first == "line 101")
        #expect(snapshot.lines.last == "line 600")
        #expect(!snapshot.ended)
        #expect(snapshot.exit == nil)
        #expect(TimelineCursor(text: snapshot.cursor) != nil)
    }

    @Test func deltasCarryWhatWasAppendedInOrderThenTheEnd() async throws {
        var writer = try writer()
        defer { writer.close() }
        let clock = ManualClock()
        let follow = try await follow(clock: clock)
        try writer.append(events: [TimelineEvent(at: Self.at, kind: .admitted)])
        try writer.append(lines: ["a", "b"])
        var events: [String] = [], lines: [String] = [], paced = false
        while lines.count < 2 || events.isEmpty {
            let delta = try #require(await next(follow, clock, paced: paced))
            paced = true
            events += delta.events.map(\.kind)
            lines += delta.lines
            #expect(delta.ended == nil)
        }
        #expect(events == ["admitted"])
        #expect(lines == ["a", "b"])
        try writer.append(events: [TimelineEvent(at: Self.at, kind: .exit, exit: 2, seconds: 1)])
        let last = try #require(await next(follow, clock, paced: true))
        #expect(last.ended == true)
        #expect(last.exit == 2)
        #expect(await follow.next() == nil, "nothing follows the end")
    }

    @Test func changesDuringTheBatchIntervalCoalesceIntoOneDelta() async throws {
        var writer = try writer()
        defer { writer.close() }
        let clock = ManualClock()
        let follow = try await follow(clock: clock)
        defer { follow.stop() }
        try writer.append(lines: ["first"])
        #expect(try #require(await follow.next()).lines == ["first"])
        async let pending = follow.next()
        await clock.waitForSleepers(1)
        #expect(clock.sleeperCount == 1, "paced: the next read waits for the batch interval")
        try writer.append(lines: ["second"])
        try writer.append(samples: [TimelineSample(at: Self.at, cpuPercent: 1, footprintBytes: 1, processes: 1)])
        try writer.append(lines: ["third"])
        clock.advance(by: TimelineFollow.batch)
        let delta = try #require(await pending)
        #expect(delta.lines == ["second", "third"])
        #expect(delta.samples.count == 1)
    }

    @Test func aRotationThatDropsUnreadLinesIsReportedSkipped() async throws {
        var writer = try writer(segmentBytes: 12)
        defer { writer.close() }
        try writer.append(lines: ["l1", "l2"])
        let clock = ManualClock()
        let follow = try await follow(clock: clock)
        defer { follow.stop() }
        #expect(follow.snapshot?.lines == ["l1", "l2"])
        // Rotates past the segment the follow points into before it reads again.
        try writer.append(lines: ["long line 3", "long line 4", "long line 5"])
        var delta = try #require(await follow.next())
        while delta.skipped != true { delta = try #require(await next(follow, clock, paced: true)) }
        #expect(delta.lines.last == "long line 5")
    }

    @Test func stopEndsAWaitingNext() async throws {
        var writer = try writer()
        defer { writer.close() }
        let follow = try await follow()
        async let waiting = follow.next()
        follow.stop()
        #expect(await waiting == nil)
        follow.stop()
    }

    @Test func aWriterGoneWithoutAnExitEndsTheTimelineWithoutOne() async throws {
        // Already gone when followed.
        var crashed = try writer(seq: 1)
        try crashed.append(events: [TimelineEvent(at: Self.at, kind: .admitted)])
        crashed.close()
        let gone = try await follow(1)
        #expect(gone.snapshot?.ended == true)
        #expect(gone.snapshot?.exit == nil)
        #expect(await gone.next() == nil)
        // Gone while followed: the poll notices the free lock.
        var live = try writer(seq: 2)
        let follow = try await follow(2, poll: .milliseconds(20))
        #expect(follow.snapshot?.ended == false)
        live.close()
        let end = try #require(await follow.next())
        #expect(end.ended == true)
        #expect(end.exit == nil)
        #expect(await follow.next() == nil)
    }

    @Test func yieldedAndUnqueuedEndTheTicket() async throws {
        var yielded = try writer(seq: 1)
        defer { yielded.close() }
        try yielded.append(events: [TimelineEvent(at: Self.at, kind: .yielded, message: "yield")])
        var unqueued = try writer(seq: 2)
        defer { unqueued.close() }
        try unqueued.append(events: [TimelineEvent(at: Self.at, kind: .unqueued, message: "queue failed")])
        for seq in [UInt64(1), 2] {
            let follow = try await follow(seq)
            #expect(follow.snapshot?.ended == true, "xcode:\(seq) ended though its writer still holds the lock")
            #expect(follow.snapshot?.exit == nil)
        }
    }

    @Test func aResumedFollowReadsOnlyWhatCameAfterItsCursor() async throws {
        var writer = try writer()
        defer { writer.close() }
        try writer.append(events: [TimelineEvent(at: Self.at, kind: .queued)])
        try writer.append(lines: ["before"])
        let first = try await follow()
        let text = try #require(first.snapshot).cursor
        let cursor = try #require(TimelineCursor(text: text))
        first.stop()
        // Written while nothing followed (the follower died): the resumed follow reads it at once.
        try writer.append(events: [TimelineEvent(at: Self.at, kind: .admitted)])
        try writer.append(lines: ["after"])
        let resumed = try await follow(after: cursor)
        defer { resumed.stop() }
        #expect(resumed.snapshot == nil, "a resume sends no snapshot")
        let delta = try #require(await resumed.next())
        #expect(delta.events.map(\.kind) == ["admitted"])
        #expect(delta.lines == ["after"])
    }

    /// An ending seen by a capped read survives a resume through the cursor: the exit status is not lost.
    @Test func aCursorCarriesAnEndingSeenBeforeTheRestWasRead() async throws {
        var writer = try writer()
        defer { writer.close() }
        try writer.append(events: [TimelineEvent(at: Self.at, kind: .exit, exit: 6, seconds: 1)])
        try writer.append(samples: (0..<70_000).map { TimelineSample(at: Self.at, cpuPercent: Double($0), footprintBytes: 1, processes: 1) })
        let dir = try #require(TimelineRead.find(live: live, pool: "xcode", seq: 1))
        let capped = TimelineRead.delta(dir, jobID: "xcode:1", after: .start)
        #expect(capped.more && capped.delta.ended == nil)
        let cursor = try #require(TimelineCursor(text: capped.delta.cursor))
        #expect(cursor == capped.cursor && cursor.ending == TimelineCursor.Ending(exit: 6))
        let rest = TimelineRead.delta(dir, jobID: "xcode:1", after: cursor)
        #expect(rest.delta.ended == true && rest.delta.exit == 6)
    }

    @Test func cursorTextRoundTripsAndRefusesAnythingElse() {
        let cursors = [
            TimelineCursor.start,
            TimelineCursor(events: 12, samples: 3, output: .init(segment: 4, offset: 99), ending: .init(exit: nil)),
            TimelineCursor(events: 1, samples: 2, output: .init(segment: 0, offset: 7), ending: .init(exit: -3)),
        ]
        for cursor in cursors { #expect(TimelineCursor(text: cursor.text) == cursor, Comment(rawValue: cursor.text)) }
        #expect(TimelineCursor.start.text == "1.0.0.0.0")
        for hostile in ["", "1", "2.0.0.0.0", "1.0.0.0", "1.0.0.0.0.x", "1.-1.0.0.0", "1.0.0.0.0.e1.2", "1.a.0.0.0", "1.0.0.0.0.ex"] {
            #expect(TimelineCursor(text: hostile) == nil, Comment(rawValue: hostile))
        }
    }

    @Test func hostileEntriesInLiveAreIgnoredOrReadAsAbsent() async throws {
        try FileManager.default.createDirectory(at: live, withIntermediateDirectories: true)
        // A symlinked dir, a plain file and a temp dir named like timelines.
        let elsewhere = temp.url.appending(path: "elsewhere", directoryHint: .isDirectory)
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
        for seq in [UInt64(1), 2, 3] { #expect(TimelineRead.find(live: live, pool: "xcode", seq: seq) == nil) }
        let follow = try await follow(4)
        let snapshot = try #require(follow.snapshot)
        #expect(snapshot.meta == nil)
        #expect(snapshot.events.isEmpty)
        #expect(snapshot.samples.isEmpty)
        #expect(snapshot.ended, "no .lock: no writer")
        #expect(TimelineRead.summaries(live: live).map(\.jobID) == ["xcode:4"])
    }

    @Test func summariesListNewestFirstWithEnds() throws {
        var old = try writer(seq: 1, enqueuedAt: Self.at)
        try old.append(events: [TimelineEvent(at: Self.at.addingTimeInterval(9), kind: .exit, exit: 1, seconds: 9)])
        old.close()
        var running = try writer(seq: 3, enqueuedAt: Self.at.addingTimeInterval(20))
        defer { running.close() }
        var crashed = try writer(seq: 2, worktree: "/elsewhere", enqueuedAt: Self.at.addingTimeInterval(10))
        crashed.close()
        let list = TimelineRead.summaries(live: live)
        #expect(list.map(\.jobID) == ["xcode:3", "xcode:2", "xcode:1"])
        #expect(list[0].ended == false && list[0].endedAt == nil && list[0].exit == nil)
        #expect(list[0].worktree == "/w/main")
        #expect(list[1].ended && list[1].exit == nil && list[1].endedAt != nil, "crashed: ended at its last write")
        #expect(list[1].worktree == "/elsewhere")
        #expect(list[2].ended && list[2].exit == 1 && list[2].endedAt == Self.at.addingTimeInterval(9))
        #expect(list[2].label == "test 1")
        #expect(list[2].command == "swift test")
    }

    @Test func aReadStoppedAtItsCapSaysMoreAndTheNextReadContinues() throws {
        var writer = try writer()
        defer { writer.close() }
        try writer.append(events: [TimelineEvent(at: Self.at, kind: .queued)])
        #expect(!TimelineRead.delta(writer.dir, jobID: "xcode:1", after: .start).more, "read to the end: nothing more")
        let count = try appendPastOneRead(&writer)
        let capped = TimelineRead.delta(writer.dir, jobID: "xcode:1", after: .start)
        #expect(capped.more, "one 4 MiB read per file: the rest waits")
        #expect(capped.delta.events.count < count + 1)
        let rest = TimelineRead.delta(writer.dir, jobID: "xcode:1", after: capped.cursor)
        #expect(!rest.more)
        #expect(capped.delta.events.count + rest.delta.events.count == count + 1, "every record once, none lost")
        #expect(rest.cursor.events > capped.cursor.events)
    }

    /// A capped read that saw the exit is not the end while records remain; the read that finishes them is, with the exit.
    @Test func anExitSeenByACappedReadEndsTheTimelineOnceTheRestIsRead() throws {
        var writer = try writer()
        defer { writer.close() }
        try writer.append(events: [TimelineEvent(at: Self.at, kind: .exit, exit: 6, seconds: 1)])
        // Samples past one read: the events read sees the exit while samples remain.
        let samples = (0..<70_000).map { TimelineSample(at: Self.at, cpuPercent: Double($0), footprintBytes: 1, processes: 1) }
        try writer.append(samples: samples)
        let capped = TimelineRead.delta(writer.dir, jobID: "xcode:1", after: .start)
        #expect(capped.more)
        #expect(capped.delta.events.map(\.kind) == ["exit"])
        #expect(capped.delta.ended == nil, "records remain")
        #expect(capped.delta.exit == nil)
        let rest = TimelineRead.delta(writer.dir, jobID: "xcode:1", after: capped.cursor)
        #expect(!rest.more)
        #expect(rest.delta.events.isEmpty, "the exit was delivered already")
        #expect(capped.delta.samples.count + rest.delta.samples.count == samples.count)
        #expect(rest.delta.ended == true)
        #expect(rest.delta.exit == 6)
    }

    /// A line past the cap loses its oldest samples first, then events, then output lines (`trimmed`); a delta its oldest
    /// lines first (`skipped`), then samples, then events. Under the cap nothing changes.
    @Test func linesPastTheCapLoseTheirOldestRecordsFirst() throws {
        let events = (0..<40).map { SlotsTimelineEvent(at: Self.at, kind: "wait", message: "event \($0)") }
        let samples = (0..<40).map { SlotsTimelineSample(at: Self.at, cpuPercent: Double($0), footprintBytes: 1, processes: 1) }
        let lines = (0..<40).map { "output line \($0)" }
        let snapshot = SlotsTimelineSnapshot(jobID: "xcode:1", meta: nil, events: events, samples: samples, lines: lines, ended: false, cursor: "c")
        let whole = try SlotsAPI.line(snapshot)
        #expect(try TimelineLine.line(snapshot, limit: whole.utf8.count) == whole)
        let limit = whole.utf8.count - 200
        let cut = try SlotsAPI.decoder().decode(SlotsTimelineSnapshot.self, from: Data(try TimelineLine.line(snapshot, limit: limit).utf8))
        #expect(try SlotsAPI.line(cut).utf8.count <= limit)
        #expect(cut.trimmed == true && cut.events == events && cut.lines == lines, "samples go first")
        #expect(cut.samples.last == samples.last && cut.samples.count < samples.count, "the newest stay")
        let tiny = try SlotsAPI.decoder().decode(SlotsTimelineSnapshot.self, from: Data(try TimelineLine.line(snapshot, limit: 400).utf8))
        #expect(tiny.samples.isEmpty && tiny.events.isEmpty && tiny.lines.count < lines.count && tiny.cursor == "c")
        let delta = SlotsTimelineDelta(jobID: "xcode:1", events: events, samples: samples, lines: lines, ended: true, exit: 1, cursor: "c")
        let deltaWhole = try SlotsAPI.line(delta)
        let deltaCut = try SlotsAPI.decoder().decode(SlotsTimelineDelta.self, from: Data(try TimelineLine.line(delta, limit: deltaWhole.utf8.count - 200).utf8))
        #expect(deltaCut.skipped == true && deltaCut.samples == samples && deltaCut.events == events, "lines go first")
        #expect(deltaCut.lines.last == lines.last && deltaCut.lines.count < lines.count)
        #expect(deltaCut.ended == true && deltaCut.exit == 1 && deltaCut.cursor == "c", "the end and the cursor always stay")
    }

    /// A non-finite number would fail the whole line: it reads as 0 (CPU) or absent (seconds).
    @Test func nonFiniteNumbersNeverFailALine() throws {
        let sample = TimelineRead.model(TimelineSample(at: Self.at, cpuPercent: .infinity, footprintBytes: 1, processes: 1))
        let event = TimelineRead.model(TimelineEvent(at: Self.at, kind: .exit, exit: 0, seconds: .nan))
        #expect(sample.cpuPercent == 0 && event.seconds == nil)
        _ = try SlotsAPI.line(SlotsTimelineDelta(jobID: "xcode:1", events: [event], samples: [sample], cursor: "1.0.0.0.0"))
    }

    /// 4 fds per follow: the dir, events, samples and the newest segment only; the poll reports only a writer gone free.
    @Test func theWatcherWatchesOnlyGrowingFilesAndPollsOnlyLiveness() async throws {
        var writer = try writer(segmentBytes: 8)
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
        var writer = try writer()
        defer { writer.close() }
        try writer.append(samples: [TimelineSample(at: Self.at, cpuPercent: 1, footprintBytes: 1, processes: 1)])
        let changes = Counter()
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
        var writer = try writer()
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

    @Test func summariesAreCappedToTheMostRecentlyModifiedDirs() throws {
        for seq in UInt64(1)...4 {
            var writer = try writer(seq: seq, enqueuedAt: Self.at.addingTimeInterval(Double(seq)))
            writer.close()
        }
        // Oldest mtime on the newest enqueue: the cap reads by mtime, the order is by enqueue time.
        var times = [timespec(tv_sec: 1, tv_nsec: 0), timespec(tv_sec: 1, tv_nsec: 0)]
        #expect(utimensat(AT_FDCWD, live.appending(path: "xcode-4-4242").path, &times, AT_SYMLINK_NOFOLLOW) == 0)
        #expect(TimelineRead.summaries(live: live, limit: 2).map(\.jobID) == ["xcode:3", "xcode:2"])
    }

    /// Appends `wait` events past one 4 MiB read; returns how many.
    private func appendPastOneRead(_ writer: inout TimelineWriter) throws -> Int {
        let padding = String(repeating: "w", count: 1_000)
        let count = TimelineReader.readLimit / 1_000 + 200
        try writer.append(events: (0..<count).map { TimelineEvent(at: Self.at, kind: .wait, message: "\($0) \(padding)") })
        return count
    }

    /// The next delta; `paced` (a delta was just returned): advances `clock` past the batch interval it sleeps first.
    private func next(_ follow: TimelineFollow, _ clock: ManualClock, paced: Bool) async -> SlotsTimelineDelta? {
        guard paced else { return await follow.next() }
        async let pending = follow.next()
        await clock.waitForSleepers(1)
        clock.advance(by: TimelineFollow.batch)
        return await pending
    }
}
