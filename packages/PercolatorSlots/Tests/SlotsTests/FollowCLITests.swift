import Darwin
import Foundation
import Slots
import SlotsClient
import Testing

/// The `follow`/`timelines` stream contract (ADR 0030, #1059) through the built binary, read like the daemon reads it
/// (`XcslotChild` in pull mode, `SlotsFollowLine`).
@Suite(.timeLimit(.minutes(1))) struct FollowCLITests {
    static let at = Date(timeIntervalSince1970: 5_000)

    private func writer(_ box: CLISandbox, seq: UInt64 = 1) throws -> TimelineWriter {
        try TimelineStore(root: box.store.root).create(meta: TimelineFollowTests.meta(seq: seq))
    }

    private func follow(_ box: CLISandbox, _ arguments: [String]) throws -> XcslotChild {
        let binary = try #require(XcslotBinary.path)
        return try XcslotChild(binary: URL(fileURLWithPath: binary), arguments: ["follow"] + arguments, environment: box.environment(), pull: true)
    }

    @Test func followPrintsTheSnapshotThenDeltasThenExitsAfterTheEnd() async throws {
        let box = try CLISandbox()
        var writer = try writer(box)
        defer { writer.close() }
        try writer.append(events: [TimelineEvent(at: Self.at, kind: .queued)])
        try writer.append(lines: ["one"])
        let child = try follow(box, ["xcode:1", "--json", "--api", "1"])
        var lines = child.lines.makeAsyncIterator()
        guard case .snapshot(let snapshot)? = await lines.next().map({ SlotsFollowLine.decode($0) }) else {
            Issue.record("expected a snapshot line"); return
        }
        #expect(snapshot.jobID == "xcode:1" && snapshot.events.map(\.kind) == ["queued"] && snapshot.lines == ["one"] && !snapshot.ended)
        try writer.append(lines: ["two"])
        try writer.append(events: [TimelineEvent(at: Self.at, kind: .exit, exit: 3, seconds: 1)])
        var collected: [String] = [], last: SlotsTimelineDelta?
        while let line = await lines.next() {
            guard case .delta(let delta) = SlotsFollowLine.decode(line) else { Issue.record("expected a delta: \(line)"); return }
            collected += delta.lines
            last = delta
        }
        #expect(collected == ["two"])
        #expect(last?.ended == true && last?.exit == 3, "the last line carries the end")
        #expect(await waitFor { child.exit != nil })
        #expect(child.exit == .status(0))
    }

    @Test func aWriterThatDiesEndsTheFollowWithoutAnExit() async throws {
        let box = try CLISandbox()
        var writer = try writer(box)
        let child = try follow(box, ["xcode:1", "--json"])
        var lines = child.lines.makeAsyncIterator()
        guard case .snapshot(let snapshot)? = await lines.next().map({ SlotsFollowLine.decode($0) }) else {
            Issue.record("expected a snapshot line"); return
        }
        #expect(!snapshot.ended)
        writer.close()  // no exit event: the writer died
        guard case .delta(let end)? = await lines.next().map({ SlotsFollowLine.decode($0) }) else { Issue.record("expected a delta"); return }
        #expect(end.ended == true && end.exit == nil)
        #expect(await lines.next() == nil)
        #expect(await waitFor { child.exit != nil })
        #expect(child.exit == .status(0))
    }

    @Test func noTimelineIsANotFoundDocumentAndBadArgumentsAreUsageErrors() async throws {
        let box = try CLISandbox()
        let missing = try await box.run(["follow", "xcode:9", "--json"])
        #expect(missing.status == 1)
        guard case .error(let error) = SlotsFollowLine.decode(missing.job.stdout.trimmingCharacters(in: .newlines)) else {
            Issue.record("expected an error document: \(missing.job.stdout)"); return
        }
        #expect(error.code == .notFound)
        for args in [["follow", "xcode", "--json"], ["follow", "xcode:1"], ["follow", "xcode:1", "--json", "--after", "junk"],
                     ["follow", "xcode:1", "--json", "--api", "2"], ["timelines"], ["timelines", "--json", "--api", "2"]] {
            let run = try await box.run(args)
            #expect(run.status == 64, Comment(rawValue: args.joined(separator: " ")))
            #expect(run.job.stdout.isEmpty)
        }
    }

    @Test func afterResumesFromTheCursorWithoutASnapshot() async throws {
        let box = try CLISandbox()
        var writer = try writer(box)
        defer { writer.close() }
        try writer.append(lines: ["before"])
        let first = try follow(box, ["xcode:1", "--json"])
        var lines = first.lines.makeAsyncIterator()
        guard case .snapshot(let snapshot)? = await lines.next().map({ SlotsFollowLine.decode($0) }) else {
            Issue.record("expected a snapshot line"); return
        }
        first.terminate()
        while await lines.next() != nil {}
        try writer.append(lines: ["after"])
        let resumed = try follow(box, ["xcode:1", "--json", "--after", snapshot.cursor])
        defer { resumed.terminate() }
        var more = resumed.lines.makeAsyncIterator()
        guard case .delta(let delta)? = await more.next().map({ SlotsFollowLine.decode($0) }) else { Issue.record("expected a delta"); return }
        #expect(delta.lines == ["after"], "only what came after the cursor")
    }

    @Test func timelinesListsTheRetainedRuns() async throws {
        let box = try CLISandbox()
        var done = try writer(box, seq: 1)
        try done.append(events: [TimelineEvent(at: Self.at, kind: .exit, exit: 0, seconds: 1)])
        done.close()
        let run = try await box.run(["timelines", "--json", "--api", "1"])
        #expect(run.status == 0)
        let document = try SlotsAPI.decoder().decode(SlotsTimelines.self, from: Data(run.job.stdout.utf8))
        #expect(document.api == 1)
        #expect(document.timelines.map(\.jobID) == ["xcode:1"])
        #expect(document.timelines.first?.ended == true && document.timelines.first?.exit == 0)
        let fresh = try CLISandbox()
        let empty = try await fresh.run(["timelines", "--json"])
        #expect(empty.status == 0, "no live/ yet")
        #expect(empty.job.stdout == #"{"api":1,"kind":"timelines","timelines":[]}"# + "\n")
    }

    /// Pull mode never drops a line and holds a writer that outruns its reader back: the child can't finish until read.
    @Test func pullModeDeliversEveryLineAndHoldsTheWriterBack() async throws {
        let count = 20_000  // ~200 KB: more than a pipe holds
        let child = try XcslotChild(
            binary: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "i=0; while [ $i -lt \(count) ]; do echo line$i; i=$((i+1)); done"],
            environment: [:], pull: true
        )
        #expect(await staysFalse(for: .milliseconds(300)) { child.exit != nil }, "blocked on a full pipe while unread")
        var read = 0, last = ""
        for await line in child.lines {
            read += 1
            last = line
        }
        #expect(read == count)
        #expect(last == "line\(count - 1)")
        #expect(await waitFor { child.exit != nil })
        #expect(child.exit == .status(0))
    }

    /// Pull mode keeps stderr for the log, throws when the binary can't be launched, and a cancelled reader stops the child.
    @Test func pullModeKeepsStderrRefusesAMissingBinaryAndStopsOnCancel() async throws {
        let failing = try XcslotChild(
            binary: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "echo out; echo broken >&2; exit 3"], environment: [:], pull: true
        )
        var lines: [String] = []
        for await line in failing.lines { lines.append(line) }
        #expect(lines == ["out"])
        #expect(await waitFor { failing.exit != nil && !failing.stderrTail.isEmpty })
        #expect(failing.exit == .status(3) && failing.stderrTail == "broken")
        #expect(throws: (any Error).self) {
            try XcslotChild(binary: URL(fileURLWithPath: "/nonexistent/xcslot"), arguments: [], environment: [:], pull: true)
        }
        let silent = try XcslotChild(binary: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "exec sleep 600"], environment: [:], pull: true)
        let reader = Task { for await _ in silent.lines {} }
        reader.cancel()
        await reader.value
        #expect(await waitFor { silent.exit != nil }, "the cancelled reader terminated the child")
        #expect(silent.exit == .signal(SIGTERM))
    }
}
