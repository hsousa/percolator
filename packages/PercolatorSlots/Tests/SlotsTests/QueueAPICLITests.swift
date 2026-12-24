import Darwin
import Foundation
import Testing

/// `xcslot prioritize … --json`, `cancel <pool>:<seq> --json` and `budget <pool> <n> --json` (ADR 0030, #1058, #1078).
@Suite(.serialized, .timeLimit(.minutes(1))) struct QueueAPICLITests {
    private func object(_ job: CLIJob) throws -> [String: Any] {
        let value = try JSONSerialization.jsonObject(with: Data(job.stdout.utf8))
        return try #require(value as? [String: Any], "stdout: \(job.stdout) stderr: \(job.stderr)")
    }

    private func priority(_ box: CLISandbox) throws -> [String: Any] {
        let data = try Data(contentsOf: box.home.appending(path: "v1/pools/xcode/priority"))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func seconds(until stamp: Any?) throws -> TimeInterval {
        let text = try #require(stamp as? String)
        return try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text).timeIntervalSinceNow
    }

    // MARK: prioritize

    @Test func prioritizeWritesThePriorityAndPrintsIt() async throws {
        let box = try CLISandbox()
        let root = try box.makeDir("root"), nested = try box.makeDir("root/nested")
        let result = try await box.run(["prioritize", root.path, "--minutes", "5", "--exclude", nested.path, "--exclude", "\(root.path)/other", "--json"])
        #expect(result.status == 0, "stderr: \(result.job.stderr)")
        let document = try object(result.job)
        #expect(document["api"] as? Int == 1)
        #expect(document["kind"] as? String == "prioritized")
        #expect(document["worktree"] as? String == root.path)
        #expect(document["exclude"] as? [String] == [nested.path, "\(root.path)/other"])
        #expect(abs(try seconds(until: document["until"]) - 300) < 60)
        let written = try priority(box)
        #expect(written["worktree"] as? String == root.path)
        #expect(written["exclude"] as? [String] == [nested.path, "\(root.path)/other"])
    }

    @Test func prioritizeDefaultsToThirtyMinutesAndAcceptsAGoneWorktree() async throws {
        let box = try CLISandbox()
        let gone = box.dir.appending(path: "gone").path
        let result = try await box.run(["prioritize", gone, "--json", "--api", "1"])
        #expect(result.status == 0, "stderr: \(result.job.stderr)")
        let document = try object(result.job)
        #expect(document["worktree"] as? String == gone)
        #expect(document["exclude"] == nil)
        #expect(abs(try seconds(until: document["until"]) - 1800) < 60)
    }

    @Test(arguments: [
        ["--minutes", "0"], ["--minutes", "-1"], ["--minutes", "x"], ["--minutes", "5", "--for", "5m"], ["--exclude"], ["--api", "1"],
        ["--json", "--api", "2"],
    ])
    func prioritizeRefusesBadArguments(_ extra: [String]) async throws {
        let box = try CLISandbox()
        let result = try await box.run(["prioritize", box.dir.path] + extra)
        #expect(result.status == 64, "\(extra): \(result.job.stderr)")
        #expect(result.job.stdout.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: box.home.appending(path: "v1/pools/xcode/priority").path))
    }

    @Test func prioritizeOnAnUnwritableStorePrintsAFailedError() async throws {
        let box = try CLISandbox()
        try Data().write(to: box.home)
        let result = try await box.run(["prioritize", box.dir.path, "--json"])
        #expect(result.status == 1)
        let document = try object(result.job)
        #expect(document["kind"] as? String == "error")
        #expect(document["code"] as? String == "failed")
    }

    @Test(arguments: [["--clear"], ["/w"]])
    func prioritizeWithoutJSONReportsAnUnusableStoreOnStderr(_ arguments: [String]) async throws {
        let box = try CLISandbox()
        try Data().write(to: box.home)
        let result = try await box.run(["prioritize"] + arguments)
        #expect(result.status == 1)
        #expect(result.job.stdout.isEmpty)
        #expect(result.job.stderr.contains("queue unavailable"), "stderr: \(result.job.stderr)")
    }

    // MARK: cancel

    @Test func cancelSignalsTheRunsProcessAndPrintsTheJob() async throws {
        let box = try CLISandbox()
        let holder = try box.launch(["run", "--"] + box.blocker("h"))
        #expect(await eventually { box.orderLines() == ["h-start"] })
        let seq = try #require(box.tickets().first?.split(separator: "-").first)
        let result = try await box.run(["cancel", "xcode:\(seq)", "--json"])
        #expect(result.status == 0, "stderr: \(result.job.stderr)")
        let document = try object(result.job)
        #expect(document["api"] as? Int == 1)
        #expect(document["kind"] as? String == "cancelled")
        #expect(document["id"] as? String == "xcode:\(seq)")
        #expect(await holder.wait() == 128 + SIGTERM)
        #expect(await eventually { box.tickets().isEmpty })

        let again = try await box.run(["cancel", "xcode:\(seq)", "--json"])
        #expect(again.status == 1)
        #expect(try object(again.job)["code"] as? String == "notFound")
    }

    @Test(arguments: ["xcode:99", "vm:1", "nopool:1"])
    func cancelOfAnUnknownJobIsNotFound(_ id: String) async throws {
        let box = try CLISandbox()
        let result = try await box.run(["cancel", id, "--json"])
        #expect(result.status == 1, "stderr: \(result.job.stderr)")
        let document = try object(result.job)
        #expect(document["kind"] as? String == "error")
        #expect(document["code"] as? String == "notFound")
    }

    @Test(arguments: [
        ["cancel"], ["cancel", "xcode:1"], ["cancel", "xcode", "--json"], ["cancel", ":1", "--json"], ["cancel", "xcode:1x", "--json"],
        ["cancel", "xcode:-1", "--json"], ["cancel", "xcode:1", "xcode:2", "--json"], ["cancel", "xcode:1", "--json", "--api", "2"],
    ])
    func cancelRefusesBadArguments(_ arguments: [String]) async throws {
        let box = try CLISandbox()
        let result = try await box.run(arguments)
        #expect(result.status == 64, "\(arguments): \(result.job.stderr)")
        #expect(result.job.stdout.isEmpty)
        // A real refusal names the command (not "unknown command").
        #expect(!result.job.stderr.contains("unknown command"))
    }

    // MARK: budget

    private func config(_ box: CLISandbox) -> URL { box.home.appending(path: "v1/config.json") }

    @Test(arguments: [("xcode", 64), ("vm", 2), ("-x", 3), ("--x", 3)])
    func budgetWritesTheConfigAndPrintsIt(_ pool: String, _ budget: Int) async throws {
        let box = try CLISandbox()
        let result = try await box.run(["budget", pool, "\(budget)", "--json", "--api", "1"])
        #expect(result.status == 0, "stderr: \(result.job.stderr)")
        let document = try object(result.job)
        #expect(document["api"] as? Int == 1)
        #expect(document["kind"] as? String == "budget")
        #expect(document["pool"] as? String == pool)
        #expect(document["budget"] as? Int == budget)
        let written = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: config(box))) as? [String: Any])
        let entry = try #require((written["pools"] as? [String: Any])?[pool] as? [String: Any])
        #expect(entry["budget"] as? Int == budget)
    }

    @Test func budgetKeepsUnknownKeysAndOtherPools() async throws {
        let box = try CLISandbox()
        try FileManager.default.createDirectory(at: config(box).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"future":{"a":1},"pools":{"xcode":{"budget":2,"note":"n"},"vm":{"budget":5}}}"#.utf8).write(to: config(box))
        let result = try await box.run(["budget", "xcode", "4", "--json"])
        #expect(result.status == 0, "stderr: \(result.job.stderr)")
        let written = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: config(box))) as? NSDictionary)
        #expect(written == ["future": ["a": 1], "pools": ["xcode": ["budget": 4, "note": "n"], "vm": ["budget": 5]]] as NSDictionary)
    }

    @Test(arguments: ["not json", "[]", #"{"pools":1}"#, #"{"pools":{"xcode":1}}"#])
    func budgetLeavesAConfigItCantEditUntouched(_ text: String) async throws {
        let box = try CLISandbox()
        try FileManager.default.createDirectory(at: config(box).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: config(box))
        let result = try await box.run(["budget", "xcode", "4", "--json"])
        #expect(result.status == 1, "stderr: \(result.job.stderr)")
        let document = try object(result.job)
        #expect(document["kind"] as? String == "error")
        #expect(document["code"] as? String == "invalidConfig")
        #expect((document["message"] as? String)?.isEmpty == false)
        #expect(try Data(contentsOf: config(box)) == Data(text.utf8))
    }

    // MARK: cores (#1299)

    @Test(arguments: [("all", #""all""#), ("fair", #""fair""#), ("12", "12")])
    func coresWritesTheConfigKeepingTheRest(_ value: String, _ stored: String) async throws {
        let box = try CLISandbox()
        try FileManager.default.createDirectory(at: config(box).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"future":{"a":1},"pools":{"vm":{"budget":2}}}"#.utf8).write(to: config(box))
        let result = try await box.run(["cores", value, "--json", "--api", "1"])
        #expect(result.status == 0, "stderr: \(result.job.stderr)")
        let document = try object(result.job)
        #expect(document["kind"] as? String == "cores")
        #expect(document["value"] as? String == value)
        let written = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: config(box))) as? NSDictionary)
        let expected = try JSONSerialization.jsonObject(
            with: Data(#"{"coresPerBuild":\#(stored),"future":{"a":1},"pools":{"vm":{"budget":2}}}"#.utf8)) as? NSDictionary
        #expect(written == expected)
        // A budget write keeps it, and `auto` removes it.
        #expect(try await box.run(["budget", "vm", "1", "--json"]).status == 0)
        #expect((try JSONSerialization.jsonObject(with: Data(contentsOf: config(box))) as? [String: Any])?["coresPerBuild"] != nil)
        #expect(try await box.run(["cores", "auto", "--json"]).status == 0)
        #expect((try JSONSerialization.jsonObject(with: Data(contentsOf: config(box))) as? [String: Any])?["coresPerBuild"] == nil)
    }

    @Test func coresOnAnUnwritableStorePrintsAFailedError() async throws {
        let box = try CLISandbox()
        try Data().write(to: box.home)
        let result = try await box.run(["cores", "fair", "--json"])
        #expect(result.status == 1)
        #expect(try object(result.job)["code"] as? String == "failed")
    }

    @Test func coresLeavesAConfigItCantEditUntouched() async throws {
        let box = try CLISandbox()
        try FileManager.default.createDirectory(at: config(box).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: config(box))
        let result = try await box.run(["cores", "fair", "--json"])
        #expect(result.status == 1)
        #expect(try object(result.job)["code"] as? String == "invalidConfig")
        #expect(try Data(contentsOf: config(box)) == Data("not json".utf8))
    }

    @Test(arguments: [
        ["cores"], ["cores", "--json"], ["cores", "fair"], ["cores", "0", "--json"], ["cores", "1025", "--json"],
        ["cores", "x", "--json"], ["cores", "1", "2", "--json"], ["cores", "fair", "--json", "--api", "2"],
    ])
    func coresRefusesBadArguments(_ arguments: [String]) async throws {
        let box = try CLISandbox()
        #expect(try await box.run(arguments).status == 64)
        #expect(!FileManager.default.fileExists(atPath: config(box).path))
    }

    /// The `xcode` pool of `status` carries the setting in force and the host's cores; others don't.
    @Test func statusCarriesCoresPerBuildOnTheXcodePool() async throws {
        let box = try CLISandbox()
        #expect(try await box.run(["budget", "vm", "1", "--json"]).status == 0)
        func xcode() async throws -> [String: Any] {
            let document = try object(try await box.run(["status", "--json", "--no-devices"]).job)
            let pools = try #require(document["pools"] as? [[String: Any]])
            #expect(pools.filter { $0["name"] as? String != "xcode" }.allSatisfy { $0["coresPerBuild"] == nil && $0["cores"] == nil })
            return try #require(pools.first { $0["name"] as? String == "xcode" })
        }
        var pool = try await xcode()
        #expect(pool["coresPerBuild"] as? String == "auto")
        #expect(pool["cores"] as? Int == ProcessInfo.processInfo.activeProcessorCount)
        #expect(try await box.run(["cores", "7", "--json"]).status == 0)
        pool = try await xcode()
        #expect(pool["coresPerBuild"] as? String == "7")
    }

    @Test func budgetOnAnUnwritableStorePrintsAFailedError() async throws {
        let box = try CLISandbox()
        try Data().write(to: box.home)
        let result = try await box.run(["budget", "xcode", "4", "--json"])
        #expect(result.status == 1)
        let document = try object(result.job)
        #expect(document["kind"] as? String == "error")
        #expect(document["code"] as? String == "failed")
    }

    @Test(arguments: [
        ["budget"], ["budget", "xcode"], ["budget", "xcode", "--json"], ["budget", "xcode", "4"], ["budget", "xcode", "0", "--json"],
        ["budget", "xcode", "65", "--json"], ["budget", "xcode", "-1", "--json"], ["budget", "xcode", "x", "--json"],
        ["budget", "Xcode", "4", "--json"], ["budget", "../x", "4", "--json"], ["budget", "xcode", "4", "5", "--json"],
        ["budget", "xcode", "4", "--json", "--api", "2"], ["budget", "vm", "3", "--json"],
    ])
    func budgetRefusesBadArguments(_ arguments: [String]) async throws {
        let box = try CLISandbox()
        let result = try await box.run(arguments)
        #expect(result.status == 64, "\(arguments): \(result.job.stderr)")
        #expect(result.job.stdout.isEmpty)
        #expect(!result.job.stderr.contains("unknown command"))
        #expect(!FileManager.default.fileExists(atPath: config(box).path))
    }
}
