import Darwin
import Foundation
import Synchronization
@testable import Slots
import SlotsClient
import Testing

@Suite(.timeLimit(.minutes(1)))
struct TimelineTests {
    // MARK: - Names and environment

    @Test func directoryNameRoundTripsWithHyphenatedPools() {
        let name = Timeline.directoryName(pool: "ui-vm", seq: 42, pid: 1234)
        #expect(name == "ui-vm-42-1234")
        let parsed = Timeline.parseDirectoryName(name)
        #expect(parsed?.pool == "ui-vm")
        #expect(parsed?.seq == 42)
        #expect(parsed?.pid == 1234)
        for bad in ["", "xcode", "xcode-1", "-1-2", "xcode-x-2", "xcode-1-y", ".lock", "Xcode-1-2", "xcode-1-2/"] {
            #expect(Timeline.parseDirectoryName(bad) == nil, "\(bad)")
        }
    }

    @Test func enabledUnlessTurnedOff() {
        #expect(Timeline.isEnabled([:]))
        #expect(Timeline.isEnabled(["XCSLOT_TIMELINE": "1"]))
        #expect(Timeline.isEnabled(["XCSLOT_TIMELINE": "garbage"]))
        for off in ["0", "false", "OFF", " no ", "False"] {
            #expect(!Timeline.isEnabled(["XCSLOT_TIMELINE": off]), "\(off)")
        }
    }

    /// The final flush's backlog deadline (#830): 1 s by default (`finish` waits 1 s more), test hook bounded.
    @Test func finalFlushDeadlineDefaultsAndIsBounded() {
        #expect(Timeline.finalFlushSeconds([:]) == 1 && Timeline.finishGrace == 1)
        #expect(Timeline.finalFlushSeconds(["XCSLOT_TIMELINE_FINAL_FLUSH": "0"]) == 0)
        #expect(Timeline.finalFlushSeconds(["XCSLOT_TIMELINE_FINAL_FLUSH": "0.5"]) == 0.5)
        #expect(Timeline.finalFlushSeconds(["XCSLOT_TIMELINE_FINAL_FLUSH": "60"]) == 60)
        for bad in ["-1", "61", "nan", "inf", "x"] {
            #expect(Timeline.finalFlushSeconds(["XCSLOT_TIMELINE_FINAL_FLUSH": bad]) == Timeline.finalFlushSeconds, "\(bad)")
        }
    }

    @Test func parentPrefersTimelineIDOverTicket() {
        #expect(Timeline.parent(["XCSLOT_TIMELINE_ID": "xcode-3-77", "XCSLOT_TICKET": "xcode:3"]) == "xcode-3-77")
        #expect(Timeline.parent(["XCSLOT_TICKET": "vm:9"]) == "vm:9")
        #expect(Timeline.parent(["XCSLOT_TIMELINE_ID": "", "XCSLOT_TICKET": ""]) == nil)
        #expect(Timeline.parent([:]) == nil)
    }

    // MARK: - Coding

    @Test func eventsAndSamplesRoundTripAndDecodeTolerantly() throws {
        let at = Date(timeIntervalSince1970: 1_800_000_000.125)
        let events = [
            TimelineEvent(at: at, kind: .queued),
            TimelineEvent(at: at, kind: .wait, message: "xcslot: waiting for xcode (1/1 used): a"),
            TimelineEvent(at: at, kind: .admitted, output: .captured),
            TimelineEvent(at: at, kind: .test, name: "foo()", result: .failed),
            TimelineEvent(at: at, kind: .exit, exit: 124, seconds: 3.5),
        ]
        for event in events {
            let data = try StoreCoding.encoder().encode(event)
            #expect(try StoreCoding.decoder().decode(TimelineEvent.self, from: data) == event)
        }
        // Unknown kind and extra keys from a newer writer survive decoding; wrong-typed optional fields default.
        let newer = #"{"at":"2027-01-15T08:00:00.000Z","kind":"futureKind","extra":1,"exit":"nope","name":7}"#
        let decoded = try StoreCoding.decoder().decode(TimelineEvent.self, from: Data(newer.utf8))
        #expect(decoded.kind.rawValue == "futureKind")
        #expect(decoded.exit == nil)
        #expect(decoded.name == nil)
        #expect(throws: (any Error).self) { try StoreCoding.decoder().decode(TimelineEvent.self, from: Data(#"{"kind":"exit"}"#.utf8)) }

        let sample = TimelineSample(at: at, cpuPercent: 250.5, footprintBytes: 1 << 30, processes: 12)
        let sampleData = try StoreCoding.encoder().encode(sample)
        #expect(try StoreCoding.decoder().decode(TimelineSample.self, from: sampleData) == sample)
        let partial = try StoreCoding.decoder().decode(TimelineSample.self, from: Data(#"{"at":"2027-01-15T08:00:00Z"}"#.utf8))
        #expect(partial.cpuPercent == 0 && partial.footprintBytes == 0 && partial.processes == 0)
    }

    @Test func metaDecodesOlderAndHostileFields() throws {
        let minimal = #"{"pool":"xcode","seq":3,"pid":99}"#
        let meta = try StoreCoding.decoder().decode(TimelineMeta.self, from: Data(minimal.utf8))
        #expect(meta.pool == "xcode" && meta.seq == 3 && meta.pid == 99)
        #expect(meta.weight == 1 && meta.label == "" && meta.parent == nil)
        let hostile = #"{"pool":"xcode","seq":3,"pid":99,"weight":-4,"label":5,"formatVersion":"x"}"#
        let clamped = try StoreCoding.decoder().decode(TimelineMeta.self, from: Data(hostile.utf8))
        #expect(clamped.weight == 1)
        #expect(clamped.formatVersion == TimelineMeta.currentFormatVersion)
    }

    // MARK: - CPU share

    @Test func cpuPercentCountsDeltasAndNewProcesses() {
        let previous: [Int32: UInt64] = [10: 1_000_000_000, 11: 500_000_000, 12: 9_000_000_000]
        // 10 used 1 s, 11 exited (dropped), 13 new with 0.5 s, 12 unchanged; over 2 s wall = 75%.
        let current: [Int32: UInt64] = [10: 2_000_000_000, 12: 9_000_000_000, 13: 500_000_000]
        #expect(TimelineSample.cpuPercent(previous: previous, current: current, elapsed: 2) == 75)
        // A pid whose counter went backwards (reused) counts from zero.
        #expect(TimelineSample.cpuPercent(previous: [5: 9_000_000_000], current: [5: 1_000_000_000], elapsed: 1) == 100)
        #expect(TimelineSample.cpuPercent(previous: [:], current: [1: 1], elapsed: 0) == 0)
    }

    // MARK: - Lines and test transitions

    @Test func linesSplitPerSourceAndClean() {
        var lines = TimelineLines()
        lines.feed(Array("a\u{1B}[31mred\u{1B}[0m\npart".utf8), source: 1)
        lines.feed(Array("other\n".utf8), source: 2)
        lines.feed(Array("ial\n\n".utf8), source: 1)
        let batch = lines.drain()
        #expect(batch.lines == ["ared", "other", "partial", ""])
        #expect(lines.drain().lines.isEmpty)
        lines.feed(Array("no newline".utf8), source: 1)
        #expect(lines.drain().lines.isEmpty)
        lines.finishPartials()
        #expect(lines.drain().lines == ["no newline"])
    }

    @Test func longLinesAreCappedAndBufferIsBounded() throws {
        var lines = TimelineLines(maxBuffered: 3)
        lines.feed(Array((String(repeating: "x", count: OutputLog.maxLineBytes + 100) + "\n").utf8), source: 0)
        let long = lines.drain().lines
        try #require(long.count == 1)
        #expect(long[0].hasSuffix(" …"))
        #expect(long[0].utf8.count <= OutputLog.maxLineBytes + 4)
        for index in 1...5 { lines.feed(Array("l\(index)\n".utf8), source: 0) }
        let batch = lines.drain()
        #expect(batch.lines == ["l3", "l4", "l5"])
        #expect(batch.droppedLines == 2)
        #expect(lines.drain().droppedLines == 0)
    }

    @Test func failedTestsOutliveDrainsDedupeAndStayBounded() {
        var lines = TimelineLines()
        #expect(lines.failedTests == FailedTests())
        lines.feed(Array("◇ Test bar() started.\n✘ Test bar() failed after 0.2 seconds with 1 issue.\n".utf8), source: 1)
        _ = lines.drain()
        let more = """
            ◇ Suite S started.
            ✘ Suite S failed after 0.3 seconds with 1 issue.
            Test Case '-[M.C testA]' started.
            Test Case '-[M.C testA]' failed (0.1 seconds).
            ◇ Test bar() started.
            ✘ Test bar() failed after 0.2 seconds with 1 issue.
            ◇ Test ok() started.
            ✔ Test ok() passed after 0.1 seconds.

            """
        lines.feed(Array(more.utf8), source: 1)
        #expect(lines.failedTests.names == ["bar()", "-[M.C testA]"])
        #expect(lines.failedTests.count == 2)

        var bounded = FailedTests()
        for index in 0..<(FailedTests.maxNames + 5) {
            bounded.add(.init(kind: .test, name: "t\(index)", result: .failed))
        }
        bounded.add(.init(kind: .test, name: "t0", result: .failed))
        #expect(bounded.names.count == FailedTests.maxNames)
        #expect(bounded.names.first == "t0")
        #expect(bounded.count == FailedTests.maxNames + 5)
    }

    @Test func testTransitionsFromSwiftTestingAndXCTest() throws {
        var lines = TimelineLines()
        let text = """
            ◇ Test foo() started.
            ✔ Test foo() passed after 0.1 seconds.
            ◇ Test bar() started.
            ✘ Test bar() failed after 0.2 seconds with 1 issue.
            ◇ Suite S started.
            Test Case '-[M.C testA]' started.
            Test Case '-[M.C testA]' passed (0.001 seconds).
            ✘ Test ghost() failed after 1 seconds.
            ◇ Test slow() started.
            ✘ Test slow() recorded an issue: Time limit was exceeded: 60 seconds
            ➜ Test skip() skipped.

            """
        lines.feed(Array(text.utf8), source: 0)
        let batch = lines.drain()
        let tests = batch.tests.map { "\($0.kind == .suite ? "suite" : "test") \($0.name) \($0.result.rawValue)" }
        #expect(tests == [
            "test foo() started", "test foo() passed", "test bar() started", "test bar() failed", "suite S started",
            "test -[M.C testA] started", "test -[M.C testA] passed", "test slow() started",
        ])
        #expect(batch.timeLimitHits == 1)
        let at = Date(timeIntervalSince1970: 7)
        let events = batch.events(at: at)
        try #require(events.map(\.kind) == Array(repeating: .test, count: 8) + [.timeLimit])
        #expect(events.allSatisfy { $0.at == at })
        #expect(events[4].suite == true && events[0].suite == nil)
        // Lines that pass the cheap "Test " filter but are no test line give nothing.
        lines.feed(Array("MyTest x\nTest Case broken\n".utf8), source: 0)
        #expect(lines.drain().tests.isEmpty)
    }

    /// A passing parameterized test's cases have no finish line: its finish closes them, each as `passed`.
    @Test func parameterizedCasesFinishWithTheirTest() {
        var lines = TimelineLines()
        let text = """
            ◇ Test p(x:) started.
            ◇ Test case passing 1 argument x → 1 to p(x:) started.
            ◇ Test case passing 1 argument x → 2 to p(x:) started.
            ✔ Test p(x:) with 2 test cases passed after 0.1 seconds.

            """
        lines.feed(Array(text.utf8), source: 0)
        let tests = lines.drain().tests.map { "\($0.name) \($0.result.rawValue)" }
        #expect(tests == [
            "p(x:) started", "case passing 1 argument x → 1 to p(x:) started", "case passing 1 argument x → 2 to p(x:) started",
            "case passing 1 argument x → 1 to p(x:) passed", "case passing 1 argument x → 2 to p(x:) passed", "p(x:) passed",
        ])
    }

    /// The output buffer stays bounded with amortized trimming: a drain never returns more than `maxBuffered`.
    @Test func bufferTrimsInBulk() {
        var lines = TimelineLines(maxBuffered: 4)
        for index in 1...11 { lines.feed(Array("l\(index)\n".utf8), source: 0) }
        let batch = lines.drain()
        #expect(batch.lines == ["l8", "l9", "l10", "l11"])
        #expect(batch.droppedLines == 7)
    }

    @Test func pruneRunsWhenOverKeepOrOncePerInterval() {
        let now = Date(timeIntervalSince1970: 100_000)
        #expect(TimelineStore.shouldPrune(entries: 51, lastPrune: now, now: now, keep: 50))
        #expect(!TimelineStore.shouldPrune(entries: 10, lastPrune: now.addingTimeInterval(-60), now: now, keep: 50))
        #expect(TimelineStore.shouldPrune(entries: 10, lastPrune: now.addingTimeInterval(-TimelineStore.pruneInterval - 1), now: now, keep: 50))
        #expect(TimelineStore.shouldPrune(entries: 1, lastPrune: nil, now: now, keep: 50))
    }

    @Test func droppedLinesBecomeATruncatedEventAndKindsAreOpen() {
        var batch = TimelineLines.Batch()
        batch.droppedLines = 3
        let events = batch.events(at: Date(timeIntervalSince1970: 1))
        #expect(events.map(\.kind) == [.truncated])
        #expect(events.first?.message == "3 output lines dropped")
        #expect(TimelineEvent.Kind(rawValue: "exit") == .exit)
    }

    // MARK: - Output segments

    @Test func segmentsRotateAtLineBoundariesKeepingTwo() {
        var segments = OutputSegments(limit: 10, keep: 2)
        let first = segments.place(["aaaa", "bbbb"])  // 5 + 5 = 10: fits exactly
        #expect(first == [.append(index: 0, Data("aaaa\nbbbb\n".utf8))])
        let second = segments.place(["cc", "dddddddddddddd", "e"])  // rotate, oversize line alone, rotate
        #expect(second == [
            .append(index: 1, Data("cc\n".utf8)),
            .append(index: 2, Data("dddddddddddddd\n".utf8)), .delete(index: 0),
            .append(index: 3, Data("e\n".utf8)), .delete(index: 1),
        ])
        #expect(segments.index == 3)
        #expect(OutputSegments.fileName(7) == "output.7")
        #expect(OutputSegments.parseIndex("output.7") == 7)
        for bad in ["output.", "output.-1", "output.x", "output.0.tmp", "events.jsonl"] { #expect(OutputSegments.parseIndex(bad) == nil) }
    }

    // MARK: - Prune selection

    @Test func pruneSelectsOldAndBeyondNewestFinished() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let finished = (0..<6).map { (name: "p-\($0)-1", endedAt: now.addingTimeInterval(-Double($0) * 60)) }
            + [(name: "old-1-1", endedAt: now.addingTimeInterval(-25 * 3600))]
        let selected = TimelineStore.toPrune(finished, now: now, maxAge: 24 * 3600, keep: 4)
        #expect(Set(selected) == ["p-4-1", "p-5-1", "old-1-1"])
        #expect(TimelineStore.toPrune([], now: now, maxAge: 1, keep: 1).isEmpty)
    }
}

/// The writer and reader over real files.
@Suite(.timeLimit(.minutes(1)))
struct TimelineFilesTests {
    let root = TempRoot()

    static func meta(seq: UInt64 = 1, pid: Int32 = 4242, parent: String? = nil) -> TimelineMeta {
        TimelineMeta(
            pool: "xcode", seq: seq, pid: pid, label: "build", command: "swift build", project: "/p", worktree: "/p", weight: 2,
            maxRun: nil, maxIdle: nil, startedAt: Date(timeIntervalSince1970: 1_000), enqueuedAt: Date(timeIntervalSince1970: 1_001),
            parent: parent
        )
    }

    @Test func writerCreatesDirHoldsLockAndReaderSeesEverything() async throws {
        let store = TimelineStore(root: root.url)
        var writer = try store.create(meta: Self.meta(parent: "vm-2-7"))
        let reader = TimelineReader(dir: writer.dir)
        #expect(writer.dir.lastPathComponent == "xcode-1-4242")
        #expect(reader.meta() == Self.meta(parent: "vm-2-7"))
        #expect(reader.holderAlive())
        let at = Date(timeIntervalSince1970: 2_000)
        try writer.append(events: [TimelineEvent(at: at, kind: .queued), TimelineEvent(at: at, kind: .admitted, output: .captured)])
        try writer.append(samples: [TimelineSample(at: at, cpuPercent: 50, footprintBytes: 10, processes: 2)])
        try writer.append(lines: ["one", "two"])
        let events = reader.events()
        #expect(events.items.map(\.kind) == [.queued, .admitted])
        try writer.append(events: [TimelineEvent(at: at, kind: .exit, exit: 0, seconds: 1)])
        let more = reader.events(from: events.next)
        #expect(more.items.map(\.kind) == [.exit])
        #expect(reader.samples().items.map(\.cpuPercent) == [50])
        #expect(reader.outputTail(lines: 10).lines == ["one", "two"])
        #expect(reader.endedAt() == at)
        writer.close()
        // A child forked by a parallel CLI test holds our fds until its exec.
        #expect(await eventually { !reader.holderAlive() })
    }

    /// A child being spawned holds a copy of the lock's descriptor until its exec: closing ends the timeline all the same.
    @Test func aClosedWriterIsGoneWhileACopyOfItsLockDescriptorIsOpen() throws {
        var writer = try TimelineStore(root: root.url).create(meta: Self.meta())
        let reader = TimelineReader(dir: writer.dir)
        let copy = dup(writer.lockFd)
        try #require(copy >= 0)
        defer { close(copy) }

        writer.close()

        #expect(!reader.holderAlive())
    }

    /// #1615: one shim judges a failed run's second run; nothing is noted without a timeline.
    @Test func aRerunIsMarkedOnceAndOnlyOnATimeline() throws {
        let store = TimelineStore(root: root.url), at = Date(timeIntervalSince1970: 1_000)
        let record = RunRecord(
            pool: "xcode", seq: 1, pid: 4242, label: "l", command: "c", project: "p", worktree: "/p", weight: 1, budget: 1,
            usedAtAdmission: 0, jobs: 1, cores: 1, enqueuedAt: at, admittedAt: at, endedAt: at, exit: 1, cpuSeconds: nil, peakMemoryBytes: nil)
        #expect(try store.beginRerun(of: record) == nil)
        var writer = try store.create(meta: Self.meta())
        writer.close()
        let reader = TimelineReader(dir: writer.dir)
        #expect(reader.rerun() == nil)
        let mark = try #require(try store.beginRerun(of: record))
        #expect(try store.beginRerun(of: record) == nil && reader.rerun() == .running)
        mark.end(RerunVerdict(passed: true))
        #expect(reader.rerun() == .passed)
    }

    @Test func createReplacesAStaleDirOfTheSameName() throws {
        let store = TimelineStore(root: root.url)
        var first = try store.create(meta: Self.meta())
        try first.append(lines: ["stale"])
        first.close()
        var second = try store.create(meta: Self.meta())
        defer { second.close() }
        #expect(TimelineReader(dir: second.dir).outputTail(lines: 10).lines.isEmpty)
    }

    @Test func outputTailAndIncrementalReadsAcrossRotation() throws {
        let store = TimelineStore(root: root.url)
        var writer = try store.create(meta: Self.meta(), segmentBytes: 12)
        defer { writer.close() }
        let reader = TimelineReader(dir: writer.dir)
        try writer.append(lines: ["l1", "l2", "l3"])
        let start = reader.outputTail(lines: 2)
        #expect(start.lines == ["l2", "l3"])
        try writer.append(lines: ["l4", "l5"])  // 9 + 3 > 12: rotates to output.1
        let next = reader.output(after: start.position)
        #expect(next.lines == ["l4", "l5"])
        #expect(!next.skipped)
        try writer.append(lines: ["long line 6", "long line 7", "long line 8"])  // rotates twice: output.1 dropped
        let after = reader.output(after: next.position)
        #expect(after.skipped, "lines in a deleted segment are reported as skipped")
        #expect(after.lines.suffix(2) == ["long line 7", "long line 8"])
        let names = try FileManager.default.contentsOfDirectory(atPath: writer.dir.path).filter { $0.hasPrefix("output.") }.sorted()
        #expect(names.count == 2)
        #expect(reader.outputTail(lines: 100).lines == ["long line 7", "long line 8"])
    }

    @Test func endingIsTheLastExitYieldOrUnqueuedEvent() throws {
        let store = TimelineStore(root: root.url)
        var writer = try store.create(meta: Self.meta(seq: 9))
        defer { writer.close() }
        let reader = TimelineReader(dir: writer.dir)
        let at = Date(timeIntervalSince1970: 3_000)
        #expect(reader.ending() == nil)
        try writer.append(events: [TimelineEvent(at: at, kind: .queued), TimelineEvent(at: at, kind: .admitted)])
        #expect(reader.ending() == nil, "running")
        try writer.append(events: [TimelineEvent(at: at, kind: .yielded)])
        #expect(reader.ending()?.kind == .yielded)
        #expect(reader.endedAt() == nil, "only an exit is an end time")
        try writer.append(events: [TimelineEvent(at: at, kind: .exit, exit: 3, seconds: 1)])
        #expect(reader.ending()?.exit == 3)
        for kind in [TimelineEvent.Kind.exit, .yielded, .unqueued] { #expect(Timeline.endingKinds.contains(kind)) }
        #expect(!Timeline.endingKinds.contains(.gaveUp), "exit 75 is followed by its exit event")
    }

    /// The daemon reads `live/` on a serial queue: a FIFO (open blocks until a writer) or a symlink planted in a timeline
    /// dir must read as absent, never block or redirect the read (#706).
    @Test func readerNeverOpensFifosOrFollowsSymlinks() async throws {
        let dir = root.url.appending(path: "live/xcode-6-1")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fifos = [Timeline.eventsFile, Timeline.samplesFile, "output.0", Timeline.lockFile].map { dir.appending(path: $0).path }
        for path in fifos { #expect(mkfifo(path, 0o644) == 0) }
        let outside = root.url.appending(path: "outside.json")
        try StoreCoding.encoder().encode(Self.meta()).write(to: outside)
        try FileManager.default.createSymbolicLink(at: dir.appending(path: Timeline.metaFile), withDestinationURL: outside)
        let finished = Mutex(false)
        let results = Mutex<(meta: Bool, events: Int, samples: Int, lines: Int, alive: Bool)?>(nil)
        let thread = Thread {
            let reader = TimelineReader(dir: dir)
            let read = (
                meta: reader.meta() != nil, events: reader.events().items.count, samples: reader.samples().items.count,
                lines: reader.outputTail(lines: 5).lines.count + reader.output(after: .init(segment: 0, offset: 0)).lines.count,
                alive: reader.holderAlive()
            )
            results.withLock { $0 = read }
            finished.withLock { $0 = true }
        }
        thread.start()
        let done = await eventually { finished.withLock { $0 } }
        // Unblock a reader stuck in open(2) so the thread ends.
        for path in fifos {
            let fd = Darwin.open(path, O_WRONLY | O_NONBLOCK)
            if fd >= 0 { Darwin.close(fd) }
        }
        #expect(done, "a FIFO in a timeline dir blocked the reader")
        let read = try #require(results.withLock { $0 })
        #expect(!read.meta, "a symlinked meta.json is not followed")
        #expect(read.events == 0 && read.samples == 0 && read.lines == 0)
        #expect(read.alive, "a .lock that isn't a regular file can't be checked: alive (never prune it)")
    }

    @Test func readerSkipsTornHostileAndOversizeLines() throws {
        let dir = root.url.appending(path: "live/xcode-5-1")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let good = String(decoding: try StoreCoding.encoder().encode(TimelineEvent(at: Date(timeIntervalSince1970: 5), kind: .queued)), as: UTF8.self)
        let oversize = "{\"at\":\"x\",\"pad\":\"" + String(repeating: "y", count: TimelineReader.maxRecordBytes) + "\"}"
        let torn = #"{"at":"2027-01-15T08:00:00Z","kind":"ex"#
        try Data("\(good)\nnot json\n\(oversize)\n[]\n\(good)\n\(torn)".utf8).write(to: dir.appending(path: "events.jsonl"))
        let reader = TimelineReader(dir: dir)
        let chunk = reader.events()
        #expect(chunk.items.count == 2)
        // The torn last line is not consumed: re-read once completed.
        let completed = try FileHandle(forWritingTo: dir.appending(path: "events.jsonl"))
        try completed.seekToEnd()
        try completed.write(contentsOf: Data("it\"}\n".utf8))
        try completed.close()
        #expect(reader.events(from: chunk.next).items.map(\.kind) == [.exit])
        try Data("garbage".utf8).write(to: dir.appending(path: "meta.json"))
        #expect(reader.meta() == nil)
        #expect(!reader.holderAlive(), "no .lock: not alive")
        #expect(reader.endedAt() == (try? Date.ISO8601FormatStyle().parse("2027-01-15T08:00:00Z")))
        #expect(TimelineReader(dir: root.url.appending(path: "missing")).events().items.isEmpty)
        #expect(TimelineReader(dir: root.url.appending(path: "missing")).outputTail(lines: 5).lines.isEmpty)
    }

    @Test func writerCapsTestEventsAndSamples() throws {
        let store = TimelineStore(root: root.url)
        var writer = try store.create(meta: Self.meta(), maxTestEvents: 2, maxSampleBytes: 200)
        defer { writer.close() }
        let at = Date(timeIntervalSince1970: 1)
        let tests = (0..<5).map { TimelineEvent(at: at, kind: .test, name: "t\($0)()", result: .started) }
        try writer.append(events: tests + [TimelineEvent(at: at, kind: .exit, exit: 0)])
        let kinds = TimelineReader(dir: writer.dir).events().items.map(\.kind)
        #expect(kinds == [.test, .test, .truncated, .exit], "lifecycle events are always written")
        for _ in 0..<10 { try writer.append(samples: [TimelineSample(at: at, cpuPercent: 1, footprintBytes: 1, processes: 1)]) }
        let samples = TimelineReader(dir: writer.dir).samples().items.count
        #expect(samples >= 1 && samples < 10)
    }

    @Test func pruneKeepsLiveAndRecentAndDeletesOldDeadAndExcess() async throws {
        let store = TimelineStore(root: root.url)
        let now = Date()
        // Finished long ago (exit event 2 days old).
        var old = try store.create(meta: Self.meta(seq: 1))
        try old.append(events: [TimelineEvent(at: now.addingTimeInterval(-48 * 3600), kind: .exit, exit: 0)])
        old.close()
        // Live and old: never pruned.
        var live = try store.create(meta: Self.meta(seq: 2))
        defer { live.close() }
        try live.append(events: [TimelineEvent(at: now.addingTimeInterval(-48 * 3600), kind: .queued)])
        // Dead holder without an exit event, mtime set 2 days back: pruned as finished.
        var crashed = try store.create(meta: Self.meta(seq: 3))
        crashed.close()
        let past = now.addingTimeInterval(-48 * 3600)
        for name in ["events.jsonl", "meta.json", "samples.jsonl"] {
            try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: crashed.dir.appending(path: name).path)
        }
        // Recent finished ones beyond keep = 2.
        for seq in UInt64(4)...6 {
            var recent = try store.create(meta: Self.meta(seq: seq))
            try recent.append(events: [TimelineEvent(at: now.addingTimeInterval(-Double(10 - seq)), kind: .exit, exit: 0)])
            recent.close()
        }
        let closed = [1, 3, 4, 5, 6].map { TimelineReader(dir: store.dir.appending(path: "xcode-\($0)-4242")) }
        #expect(await eventually { closed.allSatisfy { !$0.holderAlive() } }, "a parallel CLI test's forked child may hold our fds briefly")
        // Foreign entries are never touched.
        try Data().write(to: store.dir.appending(path: "README"))
        try store.prune(now: now, keep: 2)
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: store.dir.path))
        #expect(names.contains("xcode-2-4242"))
        #expect(names.contains("xcode-5-4242") && names.contains("xcode-6-4242"))
        #expect(!names.contains("xcode-1-4242") && !names.contains("xcode-3-4242") && !names.contains("xcode-4-4242"))
        #expect(names.contains("README"))
    }

    @Test func pruneGivesUpWhenTheLockStaysHeld() throws {
        let store = TimelineStore(root: root.url)
        try FileManager.default.createDirectory(at: store.dir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: store.lockPath, contents: nil)
        let holder = ForeignHolder(URL(fileURLWithPath: store.lockPath))
        defer { holder.crash() }
        #expect(throws: (any Error).self) { try store.prune(now: Date(), lockWait: 0.05) }
        #expect(throws: (any Error).self) { try store.create(meta: Self.meta(), lockWait: 0.05) }
    }

    /// A `.lock` that can't be opened (other than missing) counts as alive: prune never deletes what it can't check.
    @Test func unreadableLockCountsAsAlive() throws {
        let store = TimelineStore(root: root.url)
        var writer = try store.create(meta: Self.meta())
        writer.close()
        let lock = writer.dir.appending(path: Timeline.lockFile)
        #expect(chmod(lock.path, 0) == 0)
        defer { chmod(lock.path, 0o644) }
        #expect(TimelineReader(dir: writer.dir).holderAlive())
    }

    /// `create` builds the dir under a `.tmp-` name and renames it once locked, so no reader ever sees an unlocked
    /// timeline; a crashed create's temp dir (lock free) is pruned, a held one is kept.
    @Test func createRenamesIntoPlaceAndPruneSweepsTempDirs() async throws {
        let store = TimelineStore(root: root.url)
        var writer = try store.create(meta: Self.meta())
        defer { writer.close() }
        #expect(writer.dir.lastPathComponent == "xcode-1-4242")
        let names = try FileManager.default.contentsOfDirectory(atPath: store.dir.path)
        #expect(!names.contains { $0.hasPrefix(".tmp-") }, "\(names)")
        let crashed = store.dir.appending(path: ".tmp-xcode-9-1-crashed")
        try FileManager.default.createDirectory(at: crashed, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: crashed.appending(path: Timeline.lockFile).path, contents: nil)
        let busy = store.dir.appending(path: ".tmp-xcode-8-1-busy")
        try FileManager.default.createDirectory(at: busy, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: busy.appending(path: Timeline.lockFile).path, contents: nil)
        let holder = ForeignHolder(busy.appending(path: Timeline.lockFile))
        defer { holder.crash() }
        try store.prune(now: Date())
        #expect(!FileManager.default.fileExists(atPath: crashed.path))
        #expect(FileManager.default.fileExists(atPath: busy.path))
    }

    @Test func createFailsWhenLiveIsAFile() throws {
        try Data().write(to: root.url.appending(path: "live"))
        #expect(throws: (any Error).self) { try TimelineStore(root: root.url).create(meta: Self.meta()) }
    }
}
