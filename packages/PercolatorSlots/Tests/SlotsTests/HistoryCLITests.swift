import Foundation
import Slots
import Testing

/// `xcslot run` appends one `RunHistory` record per finished queued run (#683); `xcslot history` reads them. Each test
/// has its own sandbox.
@Suite(.timeLimit(.minutes(1)))
struct HistoryCLITests {
    static let meter = ["XCSLOT_METER_INTERVAL": "0.1"]

    @Test func aRunAppendsOneRecordWithItsCost() async throws {
        let box = try CLISandbox(budget: 2)
        // ~0.6 s of CPU with a 64 MB string held.
        let script = #"my $x = "a" x (64 << 20); my $t = times; 1 while times - $t < 0.6; exit 3"#
        let (status, _) = try await box.run(["run", "--label", "burn", "--", "perl", "-e", script], env: Self.meter)
        #expect(status == 3)
        let records = box.store.history.records()
        #expect(records.count == 1)
        let record = try #require(records.first)
        #expect(record.pool == "xcode" && record.label == "burn" && record.weight == 1 && record.exit == 3)
        #expect(record.command.hasPrefix("perl -e"))
        #expect(record.budget == 2)
        #expect(record.usedAtAdmission == 0)
        #expect(record.cores == ProcessInfo.processInfo.activeProcessorCount)
        #expect(record.jobs == record.cores)
        #expect(record.admittedAt != nil)
        let started = try #require(record.startedAt)
        #expect(started <= record.enqueuedAt)
        #expect(record.worktree == box.dir.path)
        #expect(try #require(record.cpuSeconds) >= 0.5, "cpu \(String(describing: record.cpuSeconds))")
        #expect(try #require(record.peakMemoryBytes) >= 60 << 20, "peak \(String(describing: record.peakMemoryBytes))")
        #expect(record.runSeconds >= 0.5)
        #expect(box.tickets().isEmpty)
    }

    @Test func aRunRecordsItsFailedTestsOnlyWhenItsTimelineParsedTheOutput() async throws {
        let box = try CLISandbox()
        let output = """
            ◇ Test bar() started.
            ✘ Test bar() failed after 0.2 seconds with 1 issue.
            ◇ Test ok() started.
            ✔ Test ok() passed after 0.1 seconds.
            """
        #expect(try await box.run(["run", "--", "/bin/sh", "-c", "printf '%s\\n' \"$0\"; exit 1", output]).status == 1)
        #expect(try await box.run(["run", "--", "/bin/sh", "-c", "echo fine"]).status == 0)
        // Timeline off: nothing parsed the output, so unknown (nil), never "none failed".
        #expect(try await box.run(["run", "--", "/bin/sh", "-c", "printf '%s\\n' \"$0\"", output], env: ["XCSLOT_TIMELINE": "0"]).status == 0)
        let records = box.store.history.records()
        #expect(records.map(\.failedTests) == [["bar()"], [], nil])
        #expect(records.map(\.failedTestCount) == [1, 0, nil])
    }

    @Test func aRunBesideAnotherRecordsTheWeightInUse() async throws {
        let box = try CLISandbox(budget: 3)
        let holder = try box.launch(["run", "--weight", "2", "--"] + box.blocker("h"))
        #expect(await eventually { box.orderLines() == ["h-start"] })
        #expect(try await box.run(["run", "--", "true"]).status == 0)
        box.go("h")
        #expect(await holder.wait() == 0)
        let records = box.store.history.records()
        #expect(records.map(\.weight) == [1, 2])
        #expect(records.first?.usedAtAdmission == 2)
        #expect(records.last?.usedAtAdmission == 0)
    }

    /// The hold, what used memory (the holder's tree at least) and nothing for the run that never waited (#1738).
    @Test func aRunHeldForMemoryRecordsTheHold() async throws {
        let box = try CLISandbox(budget: 3)
        let holder = try box.launch(["run", "--label", "first", "--"] + box.blocker("h"))
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let waiter = try box.launch(["run", "--label", "held", "--", "true"], env: ["XCSLOT_MEMORY_PRESSURE": "warn"])
        #expect(await eventually { waiter.stderr.contains("xcslot: waiting for memory") })
        box.go("h")
        #expect(await holder.wait() == 0)
        #expect(await waiter.wait() == 0)
        let records = box.store.history.records()
        #expect(records.first { $0.label == "first" }?.memoryHold == nil)
        let held = try #require(records.first { $0.label == "held" })
        let hold = try #require(held.memoryHold)
        #expect(hold.warnSeconds > 0 && hold.criticalSeconds == 0)
        #expect(hold.seconds <= held.waitSeconds + 0.01)
        let usage = try #require(hold.usage)
        #expect(usage.level == .warn)
        #expect(usage.runs.count == 1 && usage.runs.bytes > 0)
        #expect(!usage.others.isEmpty && usage.others.count <= MemoryUsage.maxOthers)
        #expect((usage.availableBytes ?? 0) > 0 && usage.swapUsedBytes != nil)
        #expect(try await box.run(["history"]).job.stdout.contains("  held for memory "))
    }

    @Test func aRunWithTheGateOffRecordsNoHold() async throws {
        let box = try CLISandbox(budget: 3)
        let holder = try box.launch(["run", "--"] + box.blocker("h"))
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let env = ["XCSLOT_MEMORY_PRESSURE": "critical", "XCSLOT_MEMORY_GATE": "0"]
        #expect(try await box.run(["run", "--label", "free", "--", "true"], env: env).status == 0)
        box.go("h")
        #expect(await holder.wait() == 0)
        let records = box.store.history.records()
        #expect(records.count == 2 && records.allSatisfy { $0.memoryHold == nil })
    }

    @Test func aRunThatGaveUpOrRanUnqueuedRecordsNothing() async throws {
        let box = try CLISandbox()
        let holder = try box.launch(["run", "--"] + box.blocker("h"))
        #expect(await eventually { box.orderLines() == ["h-start"] })
        #expect(try await box.run(["run", "--no-wait", "--", "true"]).status == 75)
        #expect(try await box.run(["run", "--", "true"], env: ["XCSLOT_DISABLE": "1"]).status == 0)
        #expect(box.store.history.records().isEmpty)
        box.go("h")
        #expect(await holder.wait() == 0)
        #expect(box.store.history.records().count == 1, "only the holder")
    }

    @Test func aWatchdogKillIsRecordedAs124() async throws {
        let box = try CLISandbox()
        let env = ["XCSLOT_KILL_GRACE": "1", "XCSLOT_SAMPLE": "/usr/bin/true"].merging(Self.meter) { $1 }
        let (status, _) = try await box.run(["run", "--max-run", "1s", "--max-idle", "0", "--", "sleep", "1000"], env: env)
        #expect(status == 124)
        #expect(box.store.history.records().map(\.exit) == [124])
    }

    @Test func historyPrintsTableAndJSONFilteredByPool() async throws {
        let box = try CLISandbox()
        let (empty, emptyJob) = try await box.run(["history"])
        #expect(empty == 0)
        #expect(emptyJob.stdout == "no runs recorded\n")
        #expect(!FileManager.default.fileExists(atPath: box.home.path), "history never creates the store")

        #expect(try await box.run(["run", "--label", "first", "--", "true"]).status == 0)
        #expect(try await box.run(["run", "--pool", "vm", "--label", "second", "--", "true"]).status == 0)
        let (text, textJob) = try await box.run(["history"])
        #expect(text == 0)
        let lines = textJob.stdout.split(separator: "\n")
        try #require(lines.count == 3)
        #expect(lines[1].contains("first") && lines[2].contains("second"))

        let (json, jsonJob) = try await box.run(["history", "--json", "--pool", "vm"])
        #expect(json == 0)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode([RunRecord].self, from: Data(jsonJob.stdout.utf8))
        #expect(decoded.map(\.label) == ["second"])
        #expect(decoded.first?.pool == "vm")
    }

    /// Five `label` runs of this sandbox's project after one `probe` run, each using two shares (cores × 2 / `budget`).
    func seed(_ box: CLISandbox, label: String, budget: Int) async throws {
        #expect(try await box.run(["run", "--label", "probe", "--", "true"]).status == 0)
        let probe = try #require(box.store.history.records().first)
        let cores = ProcessInfo.processInfo.activeProcessorCount
        for seq in UInt64(100)..<105 {
            let end = Date()
            try box.store.history.append(RunRecord(
                pool: "xcode", seq: seq, pid: 1, label: label, command: "c", project: probe.project, worktree: probe.worktree, weight: 1,
                budget: budget, usedAtAdmission: 0, jobs: cores, cores: cores, enqueuedAt: end.addingTimeInterval(-60),
                admittedAt: end.addingTimeInterval(-60), endedAt: end, exit: 0, cpuSeconds: 60 * Double(cores * 2) / Double(budget),
                peakMemoryBytes: nil
            ))
        }
    }

    @Test func autoWeightComesFromHistoryElseTheFallback() async throws {
        let box = try CLISandbox(budget: 3)
        try await seed(box, label: "heavy", budget: 3)
        #expect(try await box.run(["run", "--weight", "auto:1", "--label", "heavy", "--", "true"]).status == 0)
        #expect(try await box.run(["run", "--weight", "auto:3", "--label", "fresh", "--", "true"]).status == 0)
        #expect(try await box.run(["run", "--weight", "1", "--label", "heavy", "--", "true"]).status == 0)
        #expect(try await box.run(["run", "--pool", "vm", "--weight", "auto:1", "--label", "heavy", "--", "true"]).status == 0)
        let weights = box.store.history.records().suffix(4).map { "\($0.pool) \($0.label) \($0.weight)" }
        #expect(weights == ["xcode heavy 2", "xcode fresh 3", "xcode heavy 1", "vm heavy 1"])
    }

    @Test func historyShowsTheSuggestedWeight() async throws {
        let box = try CLISandbox(budget: 3)
        try await seed(box, label: "heavy", budget: 3)
        let (text, textJob) = try await box.run(["history"])
        #expect(text == 0)
        let lines = textJob.stdout.split(separator: "\n").map { $0.split(separator: " ").map(String.init) }
        let header = try #require(lines.first)
        let column = try #require(header.firstIndex(of: "sugg"))
        #expect(header[column - 1] == "w/budget")
        // Counted from the end: the "ended" cell holds a space, the cells after `sugg` none.
        let fromEnd = header.count - column
        // The probe's key has one sample (nothing suggested); each heavy row shows its key's suggestion.
        #expect(lines.dropFirst().map { $0[$0.count - fromEnd] } == ["-", "2", "2", "2", "2", "2"])

        let (json, jsonJob) = try await box.run(["history", "--json"])
        #expect(json == 0)
        let objects = try #require(try JSONSerialization.jsonObject(with: Data(jsonJob.stdout.utf8)) as? [[String: Any]])
        #expect(objects.map { $0["suggestedWeight"] as? Int } == [nil, 2, 2, 2, 2, 2])
        #expect(objects.last?["label"] as? String == "heavy")
    }
}
