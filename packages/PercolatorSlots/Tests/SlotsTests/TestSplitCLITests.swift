import Darwin
import Foundation
@testable import Slots
import Testing

/// The `xcodebuild` shim's test split (#1011), over `FakeVM`'s `xcodebuild` (`builds` = build runs, `host-tests` =
/// `test-without-building` runs).
@Suite(.serialized, .timeLimit(.minutes(1))) struct TestSplitCLITests {
    static let command = ["test", "-scheme", "App", "-destination", "platform=iOS Simulator,id=SIM-1", "-only-testing:AppTests"]

    struct Fixture {
        let base: VMTestCLITests.Fixture

        init() throws {
            base = try VMTestCLITests.Fixture()
            try base.write("{ objects = { }; }", to: "App.xcodeproj/project.pbxproj")
        }

        func run(_ arguments: [String] = command, tool: String = "xcodebuild", env: [String: String] = [:]) async throws
            -> (status: Int32?, job: CLIJob) {
            let job = try base.box.launch(["shim", tool, "--"] + arguments, cwd: base.project, env: base.environment(env))
            return (await job.wait(), job)
        }

        /// A recorded invocation without the `-jobs N` a queued `xcodebuild` gets (`JobsFlag`).
        func lines(_ name: String) -> [String] {
            base.lines(name).map { $0.replacingOccurrences(of: #" -jobs \d+$"#, with: "", options: .regularExpression) }
        }

        /// (pool, label) of each recorded run, in order.
        func runs() -> [(pool: String, label: String)] {
            let text = (try? String(contentsOf: base.box.home.appending(path: "v1/history/runs.jsonl"), encoding: .utf8)) ?? ""
            return text.split(separator: "\n").compactMap { line in
                guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      let pool = json["pool"] as? String, let label = json["label"] as? String else { return nil }
                return (pool, label)
            }
        }
    }

    @Test func aTestRunBuildsInXcodeAndTestsInTests() async throws {
        let fixture = try Fixture()
        let result = try await fixture.run()
        #expect(result.status == 0, "\(result.job.stderr)")
        let builds = fixture.lines("builds")
        #expect(builds == ["-scheme App -destination platform=iOS Simulator,id=SIM-1 build-for-testing"], "\(builds)")
        let tests = fixture.lines("host-tests")
        #expect(tests == ["-scheme App -destination platform=iOS Simulator,id=SIM-1 -only-testing:AppTests test-without-building"], "\(tests)")
        let runs = fixture.runs()
        #expect(runs.map(\.pool) == ["xcode", "tests"], "\(runs)")
        #expect(runs.first?.label.hasPrefix("xcodebuild build-for-testing App") == true, "\(runs)")
        #expect(runs.last?.label.hasPrefix("xcodebuild test-without-building App") == true, "\(runs)")
        #expect(result.job.stdout.contains("HOST OUTPUT"))
        for pool in ["xcode", "tests"] { #expect(fixture.base.box.tickets(pool).isEmpty) }
    }

    @Test func xcrunIsSplitToo() async throws {
        let fixture = try Fixture()
        // The real tool behind the shim: a fake `xcrun` on PATH that runs the fake `xcodebuild`.
        let xcrun = try fixture.base.box.makeDir("bin").appending(path: "xcrun")
        try FileManager.default.createSymbolicLink(at: xcrun, withDestinationURL: FakeVM.directory.appending(path: "fake-xcrun"))
        let result = try await fixture.run(
            ["xcodebuild"] + Self.command, tool: "xcrun",
            env: ["PATH": "\(xcrun.deletingLastPathComponent().path):\(FakeVM.directory.path):/usr/bin:/bin"]
        )
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.lines("builds").count == 1 && fixture.lines("host-tests").count == 1, "\(result.job.stderr)")
        #expect(fixture.runs().map(\.pool) == ["xcode", "tests"])
    }

    @Test func aFailedBuildEndsTheRunWithItsStatusBeforeAnyTest() async throws {
        let fixture = try Fixture()
        try fixture.base.set("build-status", "65")
        let result = try await fixture.run()
        #expect(result.status == 65, "\(result.job.stderr)")
        #expect(fixture.lines("host-tests").isEmpty)
        #expect(fixture.runs().map(\.pool) == ["xcode"])
    }

    @Test func theTestStepsStatusIsTheRuns() async throws {
        let fixture = try Fixture()
        try fixture.base.set("host-status", "65")
        let result = try await fixture.run()
        #expect(result.status == 65, "\(result.job.stderr)")
        #expect(fixture.runs().map(\.pool) == ["xcode", "tests"])
    }

    @Test func aPrebuiltRunGoesToTheTestsPoolAlone() async throws {
        let fixture = try Fixture()
        let result = try await fixture.run(["test-without-building", "-scheme", "App", "-destination", "platform=iOS Simulator,id=SIM-1"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.lines("builds").isEmpty)
        #expect(fixture.lines("host-tests").count == 1)
        let runs = fixture.runs()
        #expect(runs.map(\.pool) == ["tests"], "\(runs)")
    }

    @Test func theOptOutRunsTheCommandAsOneBuild() async throws {
        let fixture = try Fixture()
        let result = try await fixture.run(env: ["XCSLOT_TEST_SPLIT": "0"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.lines("builds") == [Self.command.joined(separator: " ")], "\(fixture.lines("builds"))")
        #expect(fixture.lines("host-tests").isEmpty)
        #expect(fixture.runs().map(\.pool) == ["xcode"])
    }

    /// A Mac run whose project declares no UI test target isn't routed to a VM, but it is split.
    @Test func aMacRunWithoutUITestsIsSplit() async throws {
        let fixture = try Fixture()
        let result = try await fixture.run(["test", "-scheme", "App", "-destination", "platform=macOS"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.lines("builds") == ["-scheme App -destination platform=macOS build-for-testing"])
        #expect(fixture.runs().map(\.pool) == ["xcode", "tests"])
    }
}
