import Foundation
@testable import Slots
import Testing

/// #1606: `XCSLOT_TEST_REPORT` says whether a test command proved that its tests ran and passed.
@Suite(.serialized, .timeLimit(.minutes(1))) struct TestReportCLITests {
    typealias Rerun = TestRerunCLITests
    typealias Fixture = Rerun.Fixture

    static func file(_ fixture: Fixture) -> URL { fixture.box.dir.appending(path: "report.jsonl") }

    static func reports(_ fixture: Fixture) throws -> [TestReport] {
        guard let data = try? Data(contentsOf: file(fixture)) else { return [] }
        return try data.split(separator: 0x0A).map { try JSONDecoder().decode(TestReport.self, from: $0) }
    }

    static func run(_ fixture: Fixture, _ tool: String, _ arguments: [String], rerun: Bool = true, env: [String: String] = [:])
        async throws -> (status: Int32?, stderr: String) {
        var environment = env.merging([TestReport.variable: file(fixture).path]) { $1 }
        if rerun { environment[TestRerun.variable] = "1" }
        let result = try await fixture.run(tool, arguments, env: environment)
        #expect(!fixture.calls.contains { $0.contains("leaked") }, "\(fixture.calls)")
        return (result.status, result.job.stderr)
    }

    @Test(arguments: [false, true]) func aPassingRunIsProven(rerun: Bool) async throws {
        let fixture = try Fixture()
        try fixture.set("out.1", Rerun.passed)
        try fixture.set("stream.1", Rerun.stream(failed: false))
        let result = try await Self.run(fixture, "swift", ["test"], rerun: rerun)
        #expect(result.status == 0, "\(result.stderr)")
        let report = try #require(try Self.reports(fixture).first)
        #expect(report.proven && report.reason == nil && report.testCount == 1 && report.exit == 0 && report.tool == "swift")
        #expect(report.api == 1 && report.kind == "testReport" && report.flakyTests.isEmpty)
        #expect(fixture.records.map(\.exit) == [0])
    }

    /// `swift test` and the summary check both take one finished target for a whole run.
    @Test func aTargetThatEndedMidRunFailsAnExitZero() async throws {
        let fixture = try Fixture()
        try fixture.set("out.1", Rerun.passed)
        try fixture.set("stream.1", Rerun.stream(failed: false) + TestRerunTests.event("runStarted") + "\n")
        let result = try await Self.run(fixture, "swift", ["test"])
        #expect(result.status == 1 && result.stderr.contains("did not finish"), "\(result.stderr)")
        #expect(try Self.reports(fixture).map(\.proven) == [false])
        #expect(try Self.reports(fixture).map(\.exit) == [1])
        #expect(fixture.records.map(\.exit) == [1])
        #expect(fixture.calls.count == 1)
    }

    @Test func theGuardsOptOutKeepsTheZeroButNotTheProof() async throws {
        let fixture = try Fixture()
        try fixture.set("stream.1", Rerun.stream(failed: false, ended: false))
        let result = try await Self.run(fixture, "swift", ["test"], env: [TestExitGuard.optOutVariable: "0"])
        #expect(result.status == 0, "\(result.stderr)")
        #expect(try Self.reports(fixture).map(\.proven) == [false])
    }

    @Test(arguments: [
        "", TestRerunTests.event("runStarted") + "\n" + TestRerunTests.event("runEnded") + "\n",
        TestRerunCLITests.stream(failed: true), TestRerunCLITests.stream(failed: false) + #"{"kind":"#,
    ]) func anExitZeroWithoutEvidenceIsNotProven(stream: String) async throws {
        let fixture = try Fixture()
        try fixture.set("out.1", Rerun.passed)
        try fixture.set("stream.1", stream)
        let result = try await Self.run(fixture, "swift", ["test"])
        #expect(result.status == 0, "\(result.stderr)")
        let report = try #require(try Self.reports(fixture).first)
        #expect(!report.proven && report.reason != nil)
    }

    @Test func aFlakeIsProvenAndNamed() async throws {
        let fixture = try Fixture()
        try fixture.set("out.1", Rerun.failedOutput)
        try fixture.set("status.1", "1")
        try fixture.set("stream.1", Rerun.stream(failed: true))
        try fixture.set("out.2", Rerun.passed)
        try fixture.set("stream.2", Rerun.stream(failed: false))
        let result = try await Self.run(fixture, "swift", ["test"])
        #expect(result.status == 0, "\(result.stderr)")
        let reports = try Self.reports(fixture)
        #expect(reports.count == 1, "one line per command, not per run")
        #expect(reports.first?.proven == true && reports.first?.flakyTests == ["LibTests.Outer/Inner/bad(_:)"])
    }

    @Test func aSecondRunWithoutProofIsReportedAsAFailure() async throws {
        let fixture = try Fixture()
        try fixture.set("out.1", Rerun.failedOutput)
        try fixture.set("status.1", "1")
        try fixture.set("stream.1", Rerun.stream(failed: true))
        try fixture.set("out.2", Rerun.passed)
        let result = try await Self.run(fixture, "swift", ["test"])
        #expect(result.status == 1, "\(result.stderr)")
        let report = try #require(try Self.reports(fixture).first)
        #expect(!report.proven && report.exit == 1 && report.flakyTests.isEmpty && report.failedTests == ["LibTests.Outer/Inner/bad(_:)"])
    }

    @Test func aReportAloneRunsNothingAgain() async throws {
        let fixture = try Fixture()
        try fixture.set("out.1", Rerun.failedOutput)
        try fixture.set("status.1", "1")
        try fixture.set("stream.1", Rerun.stream(failed: true))
        let result = try await Self.run(fixture, "swift", ["test"], rerun: false)
        #expect(result.status == 1 && !result.stderr.contains(TestRerun.variable), "\(result.stderr)")
        #expect(fixture.calls.count == 1)
        #expect(try Self.reports(fixture).first?.failedTests == ["LibTests.Outer/Inner/bad(_:)"])
    }

    /// The caller reads "no line" as "not proven".
    @Test func anUnsupportedOptionOrABuildLeavesNoLine() async throws {
        let fixture = try Fixture()
        let blocked = try await Self.run(fixture, "swift", ["test", "--xunit-output", "a.xml"], rerun: false)
        #expect(blocked.status == 1 || blocked.status == 0)
        #expect(blocked.stderr.contains(TestReport.variable) && blocked.stderr.contains("--xunit-output"), "\(blocked.stderr)")
        _ = try await Self.run(fixture, "swift", ["build"])
        #expect(try Self.reports(fixture).isEmpty)
    }

    @Test func eachCommandAddsALineAndAnUnwritableFileChangesNoExit() async throws {
        let fixture = try Fixture()
        for run in ["1", "2", "3"] {
            try fixture.set("out.\(run)", Rerun.passed)
            try fixture.set("stream.\(run)", Rerun.stream(failed: false))
        }
        for _ in 0..<2 { _ = try await Self.run(fixture, "swift", ["test"]) }
        #expect(try Self.reports(fixture).map(\.proven) == [true, true])
        let result = try await fixture.run("swift", ["test"], env: [TestReport.variable: "/nonexistent/report"])
        #expect(result.status == 0 && result.job.stderr.contains("not written"), "\(result.job.stderr)")
    }

    @Test(arguments: [
        (TestRerunCLITests.summary(passed: true), true, 1),
        (TestRerunCLITests.summary(passed: true, total: 0), false, 0),
        (#"{"result":"Passed","totalTestCount":2,"skippedTests":2,"failedTests":0}"#, false, 0),
        (TestRerunCLITests.summary(passed: false), false, 1),
        ("not json", false, 0),
    ]) func anXcodebuildPassIsReadFromItsBundle(summary: String, proven: Bool, count: Int) async throws {
        let fixture = try Fixture()
        try fixture.set("summary.1", summary)
        let bundle = ["-resultBundlePath", fixture.box.dir.appending(path: "a.xcresult").path]
        let result = try await Self.run(fixture, "xcodebuild", Rerun.xcodeTest + bundle)
        #expect(result.status == 0, "\(result.stderr)")
        let report = try #require(try Self.reports(fixture).first)
        #expect(report.proven == proven && report.testCount == count && report.tool == "xcodebuild", "\(report)")
    }

    /// With the guard off a relaunched host keeps its 0; its bundle may still say "Passed".
    @Test func aRelaunchedHostIsNotProven() async throws {
        let fixture = try Fixture()
        try fixture.set("out.1", "Restarting after unexpected exit, crash, or test timeout in A.b()\n")
        try fixture.set("summary.1", Rerun.summary(passed: true))
        let bundle = ["-resultBundlePath", fixture.box.dir.appending(path: "a.xcresult").path]
        let result = try await Self.run(fixture, "xcodebuild", Rerun.xcodeTest + bundle, env: [TestExitGuard.optOutVariable: "0"])
        #expect(result.status == 0, "\(result.stderr)")
        let report = try #require(try Self.reports(fixture).first)
        #expect(!report.proven && report.reason?.contains("relaunched") == true, "\(report)")
    }

    /// A log file is only read back at its end (64 KiB) for the summary: a relaunch earlier in it counts too.
    @Test func aRelaunchFarUpInALogFileIsNotProven() async throws {
        let fixture = try Fixture()
        let relaunch = "Restarting after unexpected exit, crash, or test timeout in A.b()\n"
        try fixture.set("out.1", relaunch + String(repeating: "x\n", count: 100_000))
        try fixture.set("summary.1", Rerun.summary(passed: true))
        try fixture.set("out.2", String(repeating: "x\n", count: 100_000))
        try fixture.set("summary.2", Rerun.summary(passed: true))
        let log = fixture.box.dir.appending(path: "log").path
        for name in ["a", "b"] {
            let bundle = fixture.box.dir.appending(path: "\(name).xcresult").path
            let words = ["shim", "xcodebuild", "--"] + Rerun.xcodeTest + ["-resultBundlePath", bundle]
            let result = try await fixture.box.run(
                words, launcher: ["/bin/sh", "-c", #"exec "$0" "$@" >> "$LOG" 2>&1"#],
                env: fixture.environment([TestReport.variable: Self.file(fixture).path, "LOG": log])
            )
            #expect(result.status == 0)
        }
        let reports = try Self.reports(fixture)
        #expect(reports.map(\.proven) == [false, true], "the second run appends to the log: \(reports)")
        #expect(reports.first?.reason?.contains("relaunched") == true)
    }

    /// Only the output tells of a relaunch, and a terminal's isn't captured.
    @Test(arguments: [false, true]) func anXcodebuildRunOnATerminalIsNotProven(flaky: Bool) async throws {
        let fixture = try Fixture()
        try fixture.set("status.1", flaky ? "65" : "0")
        try fixture.set("summary.1", Rerun.summary(passed: !flaky))
        try fixture.set("summary.2", Rerun.summary(passed: true))
        try fixture.set("tests.2", Rerun.passedTests)
        let bundle = fixture.box.dir.appending(path: "a.xcresult").path
        let (job, _, status) = try fixture.box.launchOnTerminal(
            ["shim", "xcodebuild", "--"] + Rerun.xcodeTest + ["-resultBundlePath", bundle],
            env: fixture.environment(Rerun.on.merging([TestReport.variable: Self.file(fixture).path]) { $1 })
        )
        _ = await job.wait()
        #expect(try String(contentsOf: status, encoding: .utf8) == "0\n", "\(job.stdout)")
        let report = try #require(try Self.reports(fixture).first)
        #expect(!report.proven && report.reason?.contains("not captured") == true, "\(report)")
        #expect(fixture.calls.count == (flaky ? 2 : 1))
    }

    @Test func aRelaunchInTheSecondRunKeepsTheFailure() async throws {
        let fixture = try Fixture()
        try fixture.set("status.1", "65")
        try fixture.set("summary.1", Rerun.summary(passed: false))
        try fixture.set("out.2", "Restarting after unexpected exit, crash, or test timeout in A.b()\n")
        try fixture.set("summary.2", Rerun.summary(passed: true))
        try fixture.set("tests.2", Rerun.passedTests)
        let bundle = ["-resultBundlePath", fixture.box.dir.appending(path: "a.xcresult").path]
        let result = try await Self.run(fixture, "xcodebuild", Rerun.xcodeTest + bundle, env: [TestExitGuard.optOutVariable: "0"])
        #expect(result.status == 65 && result.stderr.contains("relaunched"), "\(result.stderr)")
        #expect(try Self.reports(fixture).map(\.proven) == [false])
    }

    @Test(arguments: ["test", "test-without-building"]) func anXcodebuildFlakeIsProven(action: String) async throws {
        let fixture = try Fixture()
        try fixture.set("status.1", "65")
        try fixture.set("summary.1", Rerun.summary(passed: false))
        try fixture.set("summary.2", Rerun.summary(passed: true))
        try fixture.set("tests.2", Rerun.passedTests)
        let bundle = fixture.box.dir.appending(path: "a.xcresult").path
        let arguments = [action, "-scheme", "App", "-destination", "platform=macOS", "-resultBundlePath", bundle]
        let result = try await Self.run(fixture, "xcodebuild", arguments)
        #expect(result.status == 0, "\(result.stderr)")
        let reports = try Self.reports(fixture)
        #expect(reports.map(\.proven) == [true] && reports.first?.flakyTests == ["AppTests/Outer/bad()"], "\(reports)")
    }
}
