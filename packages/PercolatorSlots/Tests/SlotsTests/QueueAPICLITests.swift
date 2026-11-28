import Darwin
import Foundation
import Testing

/// `xcslot prioritize … --json` and `xcslot cancel <pool>:<seq> --json` (ADR 0030, #1058).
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
}
