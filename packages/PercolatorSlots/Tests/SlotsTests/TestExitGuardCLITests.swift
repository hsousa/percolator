import Darwin
import Foundation
@testable import Slots
import Testing

/// One shared fake `swift` (never one per test: Gatekeeper scans each new executable): prints `FAKE_SWIFT_OUTPUT`
/// (`printf %b`), exits `FAKE_SWIFT_STATUS` (0).
enum FakeSwift {
    static let directory: URL = {
        let dir = FileManager.default.temporaryDirectory.appending(path: "xcslot-fake-swift-v1")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appending(path: "swift").path
        let script = "#!/bin/sh\nprintf '%b' \"$FAKE_SWIFT_OUTPUT\"\nexit \"${FAKE_SWIFT_STATUS:-0}\"\n"
        if (try? String(contentsOfFile: path, encoding: .utf8)) != script || !FileManager.default.isExecutableFile(atPath: path) {
            let temp = "\(path).tmp-\(getpid())"
            try? script.write(toFile: temp, atomically: false, encoding: .utf8)
            chmod(temp, 0o755)
            rename(temp, path)
        }
        return dir
    }()

    static var path: String { directory.appending(path: "swift").path }
}

/// #1011: a queued test run that exits 0 without finishing exits 1 (`TestExitGuard`).
@Suite(.serialized, .timeLimit(.minutes(1))) struct TestExitGuardCLITests {
    static let summary = "✔ Test run with 3 tests in 1 suite passed after 0.1 seconds.\\n"

    @Test func aSwiftTestWithoutASummaryExits1() async throws {
        let box = try CLISandbox()
        let result = try await box.run(["run", "--", FakeSwift.path, "test"], env: ["FAKE_SWIFT_OUTPUT": "Build complete!\\n"])
        #expect(result.status == 1, "\(result.job.stderr)")
        #expect(result.job.stderr.contains("xcslot: swift test exited 0 without a test summary"), "\(result.job.stderr)")
        let history = try String(contentsOf: box.home.appending(path: "v1/history/runs.jsonl"), encoding: .utf8)
        #expect(history.contains(#""exit":1"#), "\(history)")
    }

    @Test func aSwiftTestWithASummaryKeepsItsZero() async throws {
        let box = try CLISandbox()
        let result = try await box.run(["run", "--", FakeSwift.path, "test"], env: ["FAKE_SWIFT_OUTPUT": Self.summary])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(!result.job.stderr.contains("xcslot: swift test"))
    }

    @Test func aFailureKeepsItsOwnStatus() async throws {
        let box = try CLISandbox()
        let result = try await box.run(["run", "--", FakeSwift.path, "test"], env: ["FAKE_SWIFT_STATUS": "7"])
        #expect(result.status == 7, "\(result.job.stderr)")
        #expect(!result.job.stderr.contains("xcslot: swift test"))
    }

    @Test func theOptOutKeepsTheZero() async throws {
        let box = try CLISandbox()
        let result = try await box.run(["run", "--", FakeSwift.path, "test"], env: ["XCSLOT_TEST_GUARD": "0"])
        #expect(result.status == 0, "\(result.job.stderr)")
    }

    @Test func theShimGuardsToo() async throws {
        let box = try CLISandbox()
        let result = try await box.run(
            ["shim", "swift", "--", "test"], env: ["PATH": "\(FakeSwift.directory.path):/usr/bin:/bin", "FAKE_SWIFT_OUTPUT": ""]
        )
        #expect(result.status == 1, "\(result.job.stderr)")
    }

    @Test func anXcodebuildTestWhoseHostRelaunchedExits1() async throws {
        let box = try CLISandbox()
        let script = #"echo "Restarting after unexpected exit, crash, or test timeout in A.b()"; echo "** TEST SUCCEEDED **""#
        let result = try await box.run(["run", "--", try box.fakeXcodebuild(), "-c", script, "test"])
        #expect(result.status == 1, "\(result.job.stderr)")
        #expect(result.job.stderr.contains("error: xcslot: the test host crashed and was relaunched"), "\(result.job.stderr)")
    }

    /// Parallel XCTest runs print a line per test and no summary (#1602).
    @Test func aParallelXCTestRunKeepsItsZero() async throws {
        let box = try CLISandbox()
        let result = try await box.run(
            ["run", "--", FakeSwift.path, "test", "--parallel", "--filter", "A"], env: ["FAKE_SWIFT_OUTPUT": "[1/2] Testing T.A/a\\n[2/2] Testing T.A/b\\n"]
        )
        #expect(result.status == 0, "\(result.job.stderr)")
        let cut = try await box.run(
            ["run", "--", FakeSwift.path, "test", "--parallel", "--filter", "A"], env: ["FAKE_SWIFT_OUTPUT": "[1/2] Testing T.A/a\\n"]
        )
        #expect(cut.status == 1, "\(cut.job.stderr)")
    }

    /// On a terminal nothing is captured: the 0 stands.
    @Test func uncapturedOutputIsNotJudged() async throws {
        let box = try CLISandbox()
        let status = box.dir.appending(path: "status")
        let (job, _) = try box.launchScriptOnTerminal(
            #""$0" run -- "$1" test; echo $? > "$2""#, args: [FakeSwift.path, status.path]
        )
        _ = await job.wait()
        let text = try String(contentsOf: status, encoding: .utf8)
        #expect(text == "0\n", "\(job.stderr) \(job.stdout)")
    }

    /// Only stdout captured (`swift test > out.log`, stderr on the terminal): the summary may be on the uncaptured side, so
    /// the 0 stands.
    @Test func halfCapturedOutputIsNotJudged() async throws {
        let box = try CLISandbox()
        let status = box.dir.appending(path: "status"), out = box.dir.appending(path: "out.log")
        let (job, _) = try box.launchScriptOnTerminal(
            #""$0" run -- "$1" test > "$3"; echo $? > "$2""#, args: [FakeSwift.path, status.path, out.path]
        )
        _ = await job.wait()
        let text = try String(contentsOf: status, encoding: .utf8)
        #expect(text == "0\n", "\(job.stderr) \(job.stdout)")
    }
}
