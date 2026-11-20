import Darwin
import Foundation
@testable import Slots
import Testing

/// `xcslot run` writes a per-ticket timeline under `<store>/live/` (#705, ADR 0013). Each test has its own sandbox.
@Suite(.timeLimit(.minutes(1)))
struct TimelineCLITests {
    let fixture: WatchdogCLITests.Fixture
    var box: CLISandbox { fixture.box }

    init() throws { fixture = try WatchdogCLITests.Fixture() }

    var liveDir: URL { box.home.appending(path: "v1/live") }

    /// Readers of every timeline dir, oldest seq first.
    func timelines() -> [TimelineReader] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: liveDir.path)) ?? []).compactMap { name in
            Timeline.parseDirectoryName(name).map { (name, $0.seq) }
        }
        return names.sorted { $0.1 < $1.1 }.map { TimelineReader(dir: liveDir.appending(path: $0.0)) }
    }

    func only() throws -> TimelineReader {
        let all = timelines()
        #expect(all.count == 1, "\(all.map(\.dir.lastPathComponent))")
        return try #require(all.first)
    }

    func kinds(_ reader: TimelineReader) -> [String] { reader.events().items.map(\.kind.rawValue) }

    // MARK: - Lifecycle and output

    @Test func pipedRunRecordsMetaEventsTestsAndOutput() async throws {
        let script = #"$| = 1; print "\e[1mhello\e[0m\n◇ Test a() started.\n✔ Test a() passed after 0.1 seconds.\n"; print STDERR "err line\n"; exit 3"#
        let job = try fixture.launchPiped(["run", "--label", "lbl", "--", "perl", "-e", script], status: "status")
        #expect(await job.wait() == 0)
        #expect(fixture.read("status") == "3")
        let reader = try only()
        let meta = try #require(reader.meta())
        #expect(meta.pool == "xcode" && meta.label == "lbl" && meta.parent == nil)
        #expect(meta.command.hasPrefix("perl -e"))
        #expect(reader.dir.lastPathComponent == Timeline.directoryName(pool: "xcode", seq: meta.seq, pid: meta.pid))
        let events = reader.events().items
        try #require(events.map(\.kind) == [.queued, .admitted, .test, .test, .exit], "\(events.map(\.kind.rawValue))")
        #expect(events[1].output == .captured)
        #expect(events[2].name == "a()" && events[2].result == .started)
        #expect(events[3].result == .passed)
        #expect(events.last?.exit == 3)
        #expect((events.last?.seconds ?? -1) >= 0)
        let output = reader.outputTail(lines: 50).lines
        #expect(output.contains("hello") && output.contains("err line"), "\(output)")
        #expect(!reader.holderAlive())
        #expect(!job.stdout.contains("timeline"), "no notes on success: \(job.stdout)")
    }

    @Test func regularFileStdoutIsCaptured() async throws {
        let (status, _) = try await box.run(["run", "--", "sh", "-c", "echo one; echo two; exit 0"], env: fixture.env)
        #expect(status == 0)
        let reader = try only()
        #expect(reader.events().items.first { $0.kind == .admitted }?.output == .captured)
        #expect(reader.outputTail(lines: 10).lines == ["one", "two"])
        #expect(reader.events().items.last?.exit == 0)
    }

    @Test func terminalRunIsNotCaptured() async throws {
        let (job, _, status) = try box.launchOnTerminal(["run", "--", "echo", "on a tty"], stdinFromNull: true, env: fixture.env)
        _ = await job.wait()
        #expect(((try? String(contentsOf: status, encoding: .utf8)) ?? "").hasPrefix("0"))
        let reader = try only()
        #expect(reader.events().items.first { $0.kind == .admitted }?.output == .notCaptured)
        #expect(reader.outputTail(lines: 10).lines.isEmpty)
        #expect(kinds(reader).last == "exit")
    }

    @Test func pipeWithIdleOffIsNotCaptured() async throws {
        let job = try fixture.launchPiped(["run", "--max-idle", "0", "--", "echo", "x"], status: "status")
        #expect(await job.wait() == 0)
        #expect(try only().events().items.first { $0.kind == .admitted }?.output == .notCaptured)
    }

    @Test func turnedOffWritesNothing() async throws {
        let (status, _) = try await box.run(["run", "--", "true"], env: fixture.env.merging(["XCSLOT_TIMELINE": "off"]) { $1 })
        #expect(status == 0)
        #expect(!FileManager.default.fileExists(atPath: liveDir.path))
    }

    @Test func unwritableLiveFailsOpen() async throws {
        try FileManager.default.createDirectory(at: box.home.appending(path: "v1"), withIntermediateDirectories: true)
        try Data().write(to: liveDir)
        let (status, job) = try await box.run(["run", "--", "sh", "-c", "exit 5"], env: fixture.env)
        #expect(status == 5)
        #expect(job.stderr.contains("xcslot: timeline unavailable ("), "stderr: \(job.stderr)")
        #expect(box.store.history.records().map(\.exit) == [5], "history unaffected")
    }

    @Test func nestedRunRecordsItsParent() async throws {
        let (status, _) = try await box.run(["run", "--pool", "vm", "--", box.binary, "run", "--pool", "xcode", "--", "true"], env: fixture.env)
        #expect(status == 0)
        let all = timelines()
        let outer = try #require(all.first { $0.meta()?.pool == "vm" })
        let inner = try #require(all.first { $0.meta()?.pool == "xcode" })
        #expect(inner.meta()?.parent == outer.dir.lastPathComponent)
        #expect(outer.meta()?.parent == nil)
    }

    @Test func spawnFailureEndsTheTimelineWithItsExit() async throws {
        let (status, _) = try await box.run(["run", "--", "/nonexistent/tool"], env: fixture.env)
        #expect(status == 127)
        let events = try only().events().items
        #expect(events.map(\.kind) == [.queued, .admitted, .exit])
        #expect(events.last?.exit == 127 && events.last?.message != nil)
    }

    // MARK: - Waiting

    @Test func waitLinesAndGiveUpAreEvents() async throws {
        let holder = try box.launch(["run", "--"] + box.blocker("h"), env: fixture.env)
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let waiter = try box.launch(["run", "--max-wait", "1", "--", "true"], env: fixture.env)
        #expect(await waiter.wait() == 75)
        box.go("h")
        #expect(await holder.wait() == 0)
        let all = timelines()
        #expect(all.count == 2)
        let gaveUp = try #require(all.last)
        let events = gaveUp.events().items
        #expect(events.map(\.kind).first == .queued)
        #expect(events.contains { $0.kind == .wait && ($0.message ?? "").hasPrefix("xcslot: waiting") }, "\(events)")
        let ending = events.suffix(2).map(\.kind)
        #expect(ending == [.gaveUp, .exit], "\(events.map(\.kind.rawValue))")
        #expect(events.last?.exit == 75)
        #expect(!events.contains { $0.kind == .admitted })
    }

    @Test func signalWhileWaitingEndsTheTimeline() async throws {
        let holder = try box.launch(["run", "--"] + box.blocker("h"), env: fixture.env)
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let waiter = try box.launch(["run", "--", "true"], env: fixture.env)
        #expect(await eventually { timelines().count == 2 && timelines().last?.events().items.isEmpty == false })
        waiter.signal(SIGTERM)
        #expect(await waiter.wait() == 128 + SIGTERM)
        box.go("h")
        #expect(await holder.wait() == 0)
        let events = try #require(timelines().last).events().items
        #expect(events.last?.kind == .exit && events.last?.exit == 128 + SIGTERM, "\(events.map(\.kind.rawValue))")
        #expect(events.first?.kind == .queued)
    }

    /// Output written to a regular file faster than the per-flush read budget (1 MiB) still lands in full by the exit:
    /// the final flush drains it in chunks. The deadline is raised to 30 s (#830): this debug `xcslot` parses ~2.4 MB/s
    /// (release ~40 MB/s), slower instrumented under load, so the default 1 s would truncate 1.2 MB.
    @Test func fastFileOutputIsDrainedAtExit() async throws {
        let script = #"print "x" x 100, "\n" for 1..12000; print "END\n"; exit 0"#
        let env = fixture.env.merging(["XCSLOT_TIMELINE_FINAL_FLUSH": "30"]) { $1 }
        let (status, _) = try await box.run(["run", "--", "perl", "-e", script], env: env)
        #expect(status == 0)
        let reader = try only()
        #expect(reader.outputTail(lines: 1).lines == ["END"])
        let events = reader.events().items
        #expect(!events.contains { $0.kind == .truncated })
        #expect(events.last?.kind == .exit, "the final flush finished within finish's wait")
    }

    /// A final backlog bigger than the final flush's deadline allows (#830; deadline 0 = no backlog read at all) is
    /// counted as unread and the ending still lands: `truncated` then `exit`, never a timeline that reads as died.
    @Test func finalBacklogPastTheDeadlineStillEndsWithExit() async throws {
        let script = #"print "x" x 100, "\n" for 1..40000; print "END\n"; exit 5"#
        let env = fixture.env.merging(["XCSLOT_TIMELINE_FINAL_FLUSH": "0"]) { $1 }
        let (status, _) = try await box.run(["run", "--", "perl", "-e", script], env: env)
        #expect(status == 5)
        let reader = try only()
        let events = reader.events().items
        let truncated = try #require(events.last { $0.kind == .truncated }, "\(events.map(\.kind.rawValue))")
        let unread = try #require(truncated.message.flatMap { Int64($0.split(separator: " ").first ?? "") })
        #expect(unread > 0 && truncated.message?.hasSuffix(" bytes of output not read") == true, "\(truncated.message ?? "")")
        #expect(events.last?.kind == .exit && events.last?.exit == 5, "\(events.map(\.kind.rawValue))")
        #expect(reader.outputTail(lines: 1).lines != ["END"], "the backlog past the deadline is not read")
        #expect(!reader.holderAlive())
    }

    // MARK: - Samples, rotation, watchdog

    @Test func samplesRecordTheTree() async throws {
        let script = #"my $x = "a" x (32 << 20); my $t = times; 1 while times - $t < 0.8; exit 0"#
        let (status, _) = try await box.run(["run", "--", "perl", "-e", script], env: fixture.env.merging(["XCSLOT_TIMELINE_SAMPLE": "0.1"]) { $1 })
        #expect(status == 0)
        let samples = try only().samples().items
        #expect(samples.count >= 3, "\(samples.count)")
        #expect(samples.contains { $0.cpuPercent > 30 }, "\(samples.map(\.cpuPercent))")
        #expect(samples.contains { $0.footprintBytes >= 30 << 20 })
        #expect(samples.allSatisfy { $0.processes >= 1 })
    }

    @Test func outputRotatesIntoTwoSegments() async throws {
        let env = fixture.env.merging(["XCSLOT_TIMELINE_SEGMENT_BYTES": "100"]) { $1 }
        let (status, _) = try await box.run(["run", "--", "sh", "-c", "i=0; while [ $i -lt 100 ]; do echo line-$i; i=$((i+1)); done"], env: env)
        #expect(status == 0)
        let reader = try only()
        let segments = try FileManager.default.contentsOfDirectory(atPath: reader.dir.path).filter { $0.hasPrefix("output.") }
        #expect(segments.count == 2, "\(segments)")
        #expect(reader.outputTail(lines: 1).lines == ["line-99"])
    }

    @Test func hangAndStallReportsAreEvents() async throws {
        let script = #"$| = 1; print "✘ Test slow() recorded an issue at A.swift:1:1: Time limit was exceeded: 60.000 seconds\n"; sleep 1000"#
        let job = try fixture.launchPiped(["run", "--max-run", "3s", "--max-idle", "30s", "--", "perl", "-e", script], status: "status")
        #expect(await job.wait() == 0)
        #expect(fixture.read("status") == "124")
        let events = try only().events().items
        let stall = try #require(events.first { $0.kind == .stall })
        #expect((stall.path ?? "").contains("/hangs/stall-"))
        let hang = try #require(events.first { $0.kind == .hang })
        #expect((hang.path ?? "").contains("/hangs/xcode-"))
        #expect(hang.message?.contains("max run") == true, "\(hang.message ?? "")")
        #expect(events.contains { $0.kind == .timeLimit })
        #expect(events.last?.kind == .exit && events.last?.exit == 124)
    }

    @Test func unwritableHangReportIsAHangEventWithoutPath() async throws {
        try FileManager.default.createDirectory(at: box.home.appending(path: "v1"), withIntermediateDirectories: true)
        try Data().write(to: fixture.hangsDir)
        let (status, _) = try await box.run(["run", "--max-run", "1s", "--max-idle", "0", "--", "sleep", "1000"], env: fixture.env)
        #expect(status == 124)
        let hang = try #require(try only().events().items.first { $0.kind == .hang })
        #expect(hang.path == nil)
    }

    /// A write failing mid-run (the dir was removed: rotation can't open a new segment) prints one note, stops the
    /// timeline and leaves the run's status alone.
    @Test func writeFailureMidRunFailsOpen() async throws {
        let go = fixture.file("go")
        let script = "echo first; while [ ! -e '\(go)' ]; do sleep 0.05; done; i=0; while [ $i -lt 50 ]; do echo line-$i; i=$((i+1)); done; exit 4"
        let env = fixture.env.merging(["XCSLOT_TIMELINE_SEGMENT_BYTES": "20"]) { $1 }
        let job = try box.launch(["run", "--", "sh", "-c", script], env: env)
        #expect(await eventually { timelines().first?.outputTail(lines: 5).lines == ["first"] })
        try FileManager.default.removeItem(at: try only().dir)
        FileManager.default.createFile(atPath: go, contents: nil)
        #expect(await job.wait() == 4)
        let notes = job.stderr.components(separatedBy: "xcslot: timeline unavailable (").count - 1
        #expect(notes == 1, "stderr: \(job.stderr)")
    }

    // MARK: - Retention

    @Test func enqueuePrunesFinishedTimelines() async throws {
        let store = TimelineStore(root: box.home.appending(path: "v1"))
        var old = try store.create(meta: TimelineFilesTests.meta(seq: 900, pid: 1))
        try old.append(events: [TimelineEvent(at: Date().addingTimeInterval(-3 * 24 * 3600), kind: .exit, exit: 0)])
        old.close()
        #expect(await eventually { !TimelineReader(dir: old.dir).holderAlive() })
        let (status, _) = try await box.run(["run", "--", "true"], env: fixture.env)
        #expect(status == 0)
        let names = try FileManager.default.contentsOfDirectory(atPath: liveDir.path)
        #expect(!names.contains("xcode-900-1"), "\(names)")
        #expect(timelines().count == 1)
    }
}
