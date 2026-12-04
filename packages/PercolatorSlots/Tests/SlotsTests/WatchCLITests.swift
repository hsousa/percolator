import Darwin
import Foundation
import Slots
import SlotsClient
import Testing

/// `xcslot status --json`, `watch --json`, `api` through the built binary, read with `SlotsClient` (`XcslotChild`).
@Suite(.timeLimit(.minutes(1))) struct WatchCLITests {
    static func lines(_ job: CLIJob) -> [SlotsWatchLine] {
        job.stdout.split(separator: "\n").map { SlotsWatchLine.decode($0) }
    }

    @Test func statusJSONIsTheAPIDocument() async throws {
        let box = try CLISandbox(budget: 1)
        let held = try box.store.enqueue(pool: "xcode", weight: 1, identity: testIdentity, label: "queued", command: ["make"])
        defer { held.release() }
        let status = try await box.run(["status", "--json", "--api", "1"])
        #expect(status.status == 0)
        guard case .status(let document) = SlotsWatchLine.decode(status.job.stdout.trimmingCharacters(in: .newlines)) else {
            Issue.record("expected a status document: \(status.job.stdout)"); return
        }
        #expect(document.api == 1 && document.devices == [])
        #expect(document.pools.first?.waiting.map(\.label) == ["queued"])
        #expect(document.pools.first?.waiting.first?.position == 1)
    }

    @Test func anUnsupportedVersionIsAUsageError() async throws {
        let box = try CLISandbox()
        for args in [["status", "--json", "--api", "2"], ["watch", "--json", "--api", "9"]] {
            let run = try await box.run(args)
            #expect(run.status == 64, Comment(rawValue: args.joined(separator: " ")))
            #expect(run.job.stderr.contains("not supported (supported: 1)"))
            #expect(run.job.stdout.isEmpty)
        }
        let api = try await box.run(["api"])
        #expect(api.status == 0 && api.job.stdout == "1\n")
        let json = try await box.run(["api", "--json"])
        #expect(json.job.stdout == #"{"current":1,"supported":[1]}"# + "\n")
    }

    @Test func watchPrintsTheQueueThenEveryChangeUntilTerminated() async throws {
        let box = try CLISandbox(budget: 1)
        try box.store.enqueue(pool: "xcode", weight: 1, identity: testIdentity, label: "first", command: ["make"]).release()
        let binary = try #require(XcslotBinary.path)
        let child = try XcslotChild(
            binary: URL(fileURLWithPath: binary), arguments: ["watch", "--json", "--api", "1"], environment: box.environment()
        )
        var lines = child.lines.makeAsyncIterator()
        guard case .status(let first)? = await lines.next().map({ SlotsWatchLine.decode($0) }) else { Issue.record("expected a status line"); return }
        #expect(first.pools.first?.waiting.isEmpty == true && first.devices == nil)
        let held = try box.store.enqueue(pool: "xcode", weight: 1, identity: testIdentity, label: "queued", command: ["make"])
        defer { held.release() }
        guard case .status(let second)? = await lines.next().map({ SlotsWatchLine.decode($0) }) else { Issue.record("expected a status line"); return }
        #expect(second.pools.first?.waiting.map(\.label) == ["queued"])
        child.terminate()
        while await lines.next() != nil {}
        #expect(child.exit == .signal(SIGTERM))
    }

    /// The lines end only once stderr is read to its end too: `stderrTail` after the loop is the whole tail, even when
    /// stdout closed and the child exited first (#1234: an empty tail on a loaded CI runner).
    @Test func theLinesEndOnlyAfterStderrIsRead() async throws {
        let child = try XcslotChild(
            binary: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "exec 1>&-; (sleep 0.3; echo late >&2) & exit 3"], environment: [:]
        )
        for await line in child.lines { Issue.record("unexpected line \(line)") }
        #expect(child.exit == .status(3))
        #expect(child.stderrTail == "late")
    }

    @Test func aChildThatFailsReportsItsStatusAndStderr() async throws {
        let box = try CLISandbox()
        let binary = try #require(XcslotBinary.path)
        let child = try XcslotChild(binary: URL(fileURLWithPath: binary), arguments: ["watch", "--json", "--api", "2"], environment: box.environment())
        for await line in child.lines { Issue.record("unexpected line \(line)") }
        #expect(child.exit == .status(64))
        #expect(child.stderrTail == "xcslot: api 2 not supported (supported: 1)")
        #expect(throws: (any Error).self) {
            try XcslotChild(binary: box.dir.appending(path: "missing"), arguments: [], environment: [:])
        }
    }

    @Test func watchDevicesAddsTheLeases() async throws {
        let box = try CLISandbox()
        let binary = try #require(XcslotBinary.path)
        let child = try XcslotChild(binary: URL(fileURLWithPath: binary), arguments: ["watch", "--json", "--devices"], environment: box.environment())
        defer { child.terminate() }
        var lines = child.lines.makeAsyncIterator()
        guard case .status(let first)? = await lines.next().map({ SlotsWatchLine.decode($0) }) else { Issue.record("expected a status line"); return }
        #expect(first.devices == [])
    }
}
