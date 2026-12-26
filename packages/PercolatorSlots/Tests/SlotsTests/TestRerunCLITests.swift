import Darwin
import Foundation
@testable import Slots
import SlotsClient
import Testing

/// Shared fake `swift`, `xcodebuild` and `fake-xcrun` (never one per test: Gatekeeper scans each new executable). The nth
/// `swift`/`xcodebuild` call logs its arguments to `$FAKE_TESTS_DIR/calls`, prints `out.<n>`, copies `stream.<n>` to its
/// `--event-stream-output-path` and `summary.<n>`/`tests.<n>` into its `-resultBundlePath`, and exits with `status.<n>` (0).
enum FakeTests {
    static let directory: URL = {
        let dir = FileManager.default.temporaryDirectory.appending(path: "xcslot-fake-tests-v5")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, script) in [("swift", tool), ("xcodebuild", tool), ("fake-xcrun", xcrun)] {
            let path = dir.appending(path: name).path
            if (try? String(contentsOfFile: path, encoding: .utf8)) == script, FileManager.default.isExecutableFile(atPath: path) { continue }
            let temp = "\(path).tmp-\(getpid())"
            try? script.write(toFile: temp, atomically: false, encoding: .utf8)
            chmod(temp, 0o755)
            rename(temp, path)
        }
        return dir
    }()

    private static let tool = #"""
        #!/bin/sh
        d=$FAKE_TESTS_DIR
        for word; do [ "$word" = build-for-testing ] && exit 0; done
        n=$(( $(cat "$d/count" 2> /dev/null || echo 0) + 1 ))
        echo "$n" > "$d/count"
        echo "$*" >> "$d/calls"
        [ -z "$XCSLOT_RUN_REPORT" ] || echo "leaked XCSLOT_RUN_REPORT" >> "$d/calls"
        [ -z "$XCSLOT_TEST_REPORT" ] || echo "leaked XCSLOT_TEST_REPORT" >> "$d/calls"
        [ -z "$XCSLOT_RERUN_OF" ] || echo "leaked XCSLOT_RERUN_OF" >> "$d/calls"
        stream= bundle= previous=
        for word; do
          case "$previous" in --event-stream-output-path) stream=$word ;; -resultBundlePath) bundle=$word ;; esac
          previous=$word
        done
        [ ! -f "$d/early.$n" ] || exit "$(cat "$d/early.$n")"
        [ -z "$stream" ] || [ ! -f "$d/stream.$n" ] || cat "$d/stream.$n" > "$stream"
        if [ -n "$bundle" ] && [ -f "$d/summary.$n" ]; then
          mkdir -p "$bundle"
          cp "$d/summary.$n" "$bundle/summary.json"
          [ ! -f "$d/tests.$n" ] || cp "$d/tests.$n" "$bundle/tests.json"
        fi
        [ ! -f "$d/out.$n" ] || cat "$d/out.$n"
        [ ! -e "$d/blocks.$n" ] || { : > "$d/started"; i=0; while [ ! -e "$d/go" ] && [ $i -lt 300 ]; do sleep 0.1; i=$((i+1)); done; }
        [ ! -e "$d/blocks" ] || { : > "$d/started"; sleep 60; }
        exit "$(cat "$d/status.$n" 2> /dev/null || echo 0)"

        """#

    /// `xcresulttool get test-results <summary|tests> --path <bundle> --compact`
    private static let xcrun = "#!/bin/sh\ncat \"$6/$4.json\"\n"
}

/// #1602: a run whose filter matched nothing fails; `XCSLOT_RERUN_FAILED=1` runs failed suites once more.
@Suite(.serialized, .timeLimit(.minutes(1))) struct TestRerunCLITests {
    struct Fixture {
        let box: CLISandbox
        let control: URL

        init() throws {
            box = try CLISandbox()
            control = try box.makeDir("control")
        }

        func set(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: control.appending(path: name)) }

        func environment(_ extra: [String: String]) -> [String: String] {
            [
                "PATH": "\(FakeTests.directory.path):/usr/bin:/bin", "FAKE_TESTS_DIR": control.path, "HOME": box.dir.path,
                "XCSLOT_XCRUN": FakeTests.directory.appending(path: "fake-xcrun").path,
            ].merging(extra) { $1 }
        }

        func run(_ tool: String, _ arguments: [String], env: [String: String] = [:]) async throws -> (status: Int32?, job: CLIJob) {
            try await box.run(["shim", tool, "--"] + arguments, env: environment(env))
        }

        /// Each call without what the queue adds (`-j N`) and with temporary paths as `<path>`.
        var calls: [String] {
            ((try? String(contentsOf: control.appending(path: "calls"), encoding: .utf8)) ?? "").split(separator: "\n").map {
                String($0).replacing(#/ -(j|jobs) \d+/#, with: "").replacing(#/ (--event-stream-output-path|-resultBundlePath) \S+/#) { " \($0.1) <path>" }
            }
        }

        var records: [RunRecord] { box.store.history.records() }

        /// What `xcslot timelines` says, oldest first.
        func timelines() async throws -> [SlotsTimelines.Summary] {
            let run = try await box.run(["timelines", "--json"])
            return try SlotsAPI.decoder().decode(SlotsTimelines.self, from: Data(run.job.stdout.utf8)).timelines.reversed()
        }
    }

    static let on = ["XCSLOT_RERUN_FAILED": "1"]
    static let noMatch = "warning: No matching test cases were run\n"
    static let passed = "✔ Test run with 1 test in 1 suite passed after 0.1 seconds.\n"
    static let failedOutput = """
        ✘ Test run with 2 tests in 2 suites failed after 0.1 seconds with 1 issue.
        Note: Some test targets reported failures:
          - LibTests (Swift Testing)

        """
    static let id = "LibTests.Outer/Inner/bad(_:)/t.swift:7:4"

    static func stream(failed: Bool, ended: Bool = true) -> String {
        var lines = [
            #"{"kind":"test","payload":{"id":"\#(id)","kind":"function","name":"bad(_:)"}}"#,
            #"{"kind":"event","payload":{"kind":"runStarted"}}"#,
        ]
        if failed {
            lines.append(#"{"kind":"event","payload":{"kind":"issueRecorded","testID":"\#(id)","issue":{"isFailure":true,"isKnown":false}}}"#)
        }
        lines.append(#"{"kind":"event","payload":{"kind":"testEnded","testID":"\#(id)"}}"#)
        if ended { lines.append(#"{"kind":"event","payload":{"kind":"runEnded"}}"#) }
        return lines.joined(separator: "\n") + "\n"
    }

    static func summary(passed: Bool, total: Int = 1, text: String = "Expectation failed") -> String {
        passed ? #"{"result":"Passed","totalTestCount":\#(total),"failedTests":0,"testFailures":[]}"#
            : #"{"result":"Failed","totalTestCount":\#(total),"failedTests":1,"testFailures":[{"failureText":"\#(text)","targetName":"AppTests","testIdentifierString":"Outer/bad()"}]}"#
    }
    static let passedTests = #"{"testNodes":[{"nodeType":"Test Plan","name":"App","result":"Passed","children":[{"nodeType":"Unit test bundle","name":"AppTests","result":"Passed","children":[{"nodeType":"Test Case","name":"bad()","nodeIdentifier":"Outer/bad()","result":"Passed"}]}]}]}"#
    static let xcodeTest = ["test-without-building", "-scheme", "App", "-destination", "platform=macOS"]

    // MARK: A filter without a match

    @Test func aSwiftFilterThatMatchesNothingFails() async throws {
        let fixture = try Fixture()
        try fixture.set("out.1", Self.noMatch)
        let result = try await fixture.run("swift", ["test", "--filter", "Renamed"])
        #expect(result.status == 1, "\(result.job.stderr)")
        #expect(result.job.stderr.contains("Renamed") && result.job.stderr.contains("XCSLOT_ALLOW_NO_TESTS=1"), "\(result.job.stderr)")
        #expect(fixture.records.map(\.exit) == [1])
    }

    @Test func theOptOutAllowsAFilterWithoutAMatch() async throws {
        let fixture = try Fixture()
        try fixture.set("out.1", Self.noMatch)
        let result = try await fixture.run("swift", ["test", "--filter", "Renamed"], env: ["XCSLOT_ALLOW_NO_TESTS": "1"])
        #expect(result.status == 0, "\(result.job.stderr)")
    }

    @Test func anXcodebuildSelectionThatMatchesNothingFails() async throws {
        let fixture = try Fixture()
        try fixture.set("summary.1", #"{"result":"unknown","totalTestCount":0,"failedTests":0,"testFailures":[]}"#)
        let bundle = ["-resultBundlePath", fixture.box.dir.appending(path: "a.xcresult").path]
        let result = try await fixture.run("xcodebuild", Self.xcodeTest + bundle + ["-only-testing:AppTests/Renamed"])
        #expect(result.status == 1, "\(result.job.stderr)")
        #expect(result.job.stderr.contains("AppTests/Renamed") && result.job.stderr.contains("XCSLOT_ALLOW_NO_TESTS=1"), "\(result.job.stderr)")
        let empty = try await fixture.run("xcodebuild", Self.xcodeTest + bundle + ["-only-testing:AppTests"])
        #expect(empty.status == 0, "an empty target isn't a wrong name: \(empty.job.stderr)")
    }

    /// `-quiet` prints neither a count nor the bundle's path: the run's own bundle in its DerivedData says it.
    @Test func aQuietRunIsReadFromItsDerivedData() async throws {
        let fixture = try Fixture()
        let derived = fixture.box.dir.appending(path: "dd")
        let logs = derived.appending(path: "Logs/Test")
        let old = logs.appending(path: "Old.xcresult"), new = logs.appending(path: "New.xcresult")
        for bundle in [old, new] {
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
            try Data(Self.summary(passed: true, total: bundle == old ? 3 : 0).utf8).write(to: bundle.appending(path: "summary.json"))
        }
        // Written "during" the run: its date is ahead of the start.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: new.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: old.path)
        let arguments = Self.xcodeTest + ["-derivedDataPath", derived.path, "-only-testing:AppTests/Renamed"]
        let result = try await fixture.run("xcodebuild", arguments)
        #expect(result.status == 1, "\(result.job.stderr)")
        // Two new ones: another run shares the folder, so neither is known to be this run's.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: old.path)
        let shared = try await fixture.run("xcodebuild", arguments)
        #expect(shared.status == 0, "\(shared.job.stderr)")
    }

    @Test func anXcodebuildRunWithoutReadableEvidenceKeepsItsZero() async throws {
        let fixture = try Fixture()
        let result = try await fixture.run("xcodebuild", Self.xcodeTest + ["-only-testing:AppTests/Renamed"])
        #expect(result.status == 0, "\(result.job.stderr)")
    }

    // MARK: Rerun

    @Test func aFailedSuiteThatThenPassesIsAFlake() async throws {
        let fixture = try Fixture()
        try fixture.set("out.1", Self.failedOutput)
        try fixture.set("status.1", "1")
        try fixture.set("stream.1", Self.stream(failed: true))
        try fixture.set("out.2", Self.passed)
        try fixture.set("stream.2", Self.stream(failed: false))
        let result = try await fixture.run("swift", ["test", "--filter", "LibTests", "--skip", "Slow"], env: Self.on)
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.calls == [
            "test --event-stream-output-path <path> --filter LibTests --skip Slow",
            #"test --event-stream-output-path <path> --filter ^LibTests\.Outer\/Inner\/ --skip Slow"#,
        ], "\(fixture.calls)")
        #expect(result.job.stderr.contains("flaky") && result.job.stderr.contains("LibTests.Outer/Inner/bad(_:)"), "\(result.job.stderr)")
        #expect(fixture.records.map(\.exit) == [1, 0])
        let history = try await fixture.box.run(["history"])
        #expect(history.job.stdout.contains("  flaky 1: LibTests.Outer/Inner/bad(_:)"), "\(history.job.stdout)")
        let runs = try await fixture.timelines()
        #expect(runs.map(\.rerunOf) == [nil, runs[0].jobID] && runs.map(\.rerun) == [.passed, nil], "\(runs)")
        #expect(fixture.box.tickets().isEmpty)
    }

    /// The first run is being run again from before the second one is queued until the shim judged it, or died.
    @Test func aSecondRunIsLinkedWhileItRuns() async throws {
        let fixture = try Fixture()
        try fixture.set("out.1", Self.failedOutput)
        try fixture.set("status.1", "1")
        try fixture.set("stream.1", Self.stream(failed: true))
        try fixture.set("blocks.2", "")
        let job = try fixture.box.launch(["shim", "swift", "--", "test"], env: fixture.environment(Self.on))
        let started = fixture.control.appending(path: "started").path
        #expect(await waitFor { FileManager.default.fileExists(atPath: started) }, "\(job.stderr)")
        let runs = try await fixture.timelines()
        #expect(runs.map(\.ended) == [true, false] && runs.last?.rerunOf == runs.first?.jobID && runs.map(\.rerun) == [.running, nil], "\(runs)")
        // Killed before it can judge.
        kill(job.pid, SIGKILL)
        _ = await job.wait()
        #expect(try await fixture.timelines().map(\.rerun) == [nil, nil])
        try fixture.set("go", "")
        #expect(await waitFor { fixture.box.tickets().isEmpty })
        #expect(try await fixture.timelines().map(\.rerun) == [nil, nil])
    }

    @Test func aRunThatIsNoRerunIgnoresAnInheritedLinkInItsChildren() async throws {
        let fixture = try Fixture()
        let result = try await fixture.run("swift", ["test"], env: ["XCSLOT_RERUN_OF": "xcode:1", "XCSLOT_DISABLE": "1"])
        #expect(result.status == 0 && fixture.calls == ["test"], "\(fixture.calls) \(result.job.stderr)")
    }

    @Test func withoutTheOptInNothingRunsAgain() async throws {
        let fixture = try Fixture()
        try fixture.set("out.1", Self.failedOutput)
        try fixture.set("status.1", "1")
        let result = try await fixture.run("swift", ["test"])
        #expect(result.status == 1)
        #expect(fixture.calls == ["test"], "\(fixture.calls)")
    }

    struct Case: Sendable, CustomTestStringConvertible {
        var testDescription: String
        var output = TestRerunCLITests.failedOutput
        var first = TestRerunCLITests.stream(failed: true)
        var secondStatus = "0"
        var second: String?
        var runs: Int
    }

    @Test(arguments: [
        Case(testDescription: "a crash hides tests", first: stream(failed: true, ended: false), second: stream(failed: false), runs: 1),
        Case(testDescription: "no event stream", first: "", second: stream(failed: false), runs: 1),
        Case(testDescription: "an unexplained target", output: failedOutput + "  - OtherTests (XCTest)\n", second: stream(failed: false), runs: 1),
        Case(testDescription: "a build error", output: "error: x\n", first: "", second: stream(failed: false), runs: 1),
        Case(testDescription: "fails twice", secondStatus: "1", second: stream(failed: true), runs: 2),
        Case(testDescription: "exit 0 with a failure", second: stream(failed: true), runs: 2),
        Case(testDescription: "exit 0 without proof", second: nil, runs: 2),
        Case(testDescription: "a second run that didn't finish", second: stream(failed: false, ended: false), runs: 2),
    ]) func aFailureStaysOne(_ item: Case) async throws {
        let fixture = try Fixture()
        try fixture.set("out.1", item.output)
        try fixture.set("status.1", "1")
        try fixture.set("stream.1", item.first)
        try fixture.set("out.2", Self.passed)
        try fixture.set("status.2", item.secondStatus)
        if let second = item.second { try fixture.set("stream.2", second) }
        let result = try await fixture.run("swift", ["test"], env: Self.on)
        #expect(result.status == 1, "\(result.job.stderr)")
        #expect(fixture.calls.count == item.runs, "\(fixture.calls)")
        #expect(fixture.records.count == item.runs)
        let runs = try await fixture.timelines()
        #expect(runs.map(\.rerunOf) == (item.runs == 2 ? [nil, runs[0].jobID] : [nil]), "\(runs)")
        #expect(runs.allSatisfy { $0.rerun == nil }, "exit 0 alone is no pass: \(runs)")
        #expect(!result.job.stderr.contains("flaky"), "\(result.job.stderr)")
        #expect(result.job.stderr.contains("XCSLOT_RERUN_FAILED"), "says why it stays a failure: \(result.job.stderr)")
    }

    @Test func aHungOrGivenUpRunIsNeverRunAgain() async throws {
        for status in ["75", "124", "143"] {
            let fixture = try Fixture()
            try fixture.set("out.1", Self.failedOutput)
            try fixture.set("status.1", status)
            try fixture.set("stream.1", Self.stream(failed: true))
            let result = try await fixture.run("swift", ["test"], env: Self.on)
            #expect(result.status == Int32(status), "\(result.job.stderr)")
            #expect(fixture.calls.count == 1)
        }
    }

    @Test func aRunWhoseReportsARerunWouldReplaceIsNotRunAgain() async throws {
        let fixture = try Fixture()
        try fixture.set("status.1", "1")
        let result = try await fixture.run("swift", ["test", "--enable-code-coverage"], env: Self.on)
        #expect(result.status == 1)
        #expect(fixture.calls == ["test --enable-code-coverage"], "\(fixture.calls)")
        #expect(result.job.stderr.contains("--enable-code-coverage"), "\(result.job.stderr)")
    }

    @Test(arguments: [false, true]) func aFailedXcodebuildSuiteThatThenPassesIsAFlake(split: Bool) async throws {
        let fixture = try Fixture()
        let bundle = fixture.box.dir.appending(path: "mine.xcresult")
        try fixture.set("status.1", "65")
        try fixture.set("summary.1", Self.summary(passed: false))
        try fixture.set("summary.2", Self.summary(passed: true))
        try fixture.set("tests.2", Self.passedTests)
        let action = split ? "test" : "test-without-building"
        let result = try await fixture.run(
            "xcodebuild", [action, "-scheme", "App", "-destination", "platform=macOS", "-only-testing:AppTests", "-resultBundlePath", bundle.path],
            env: Self.on
        )
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.calls.count == 2, "\(fixture.calls)")
        #expect(fixture.calls.last?.contains("-only-testing:AppTests/Outer") == true, "\(fixture.calls)")
        #expect(fixture.calls.last?.contains("-only-testing:AppTests ") == false, "\(fixture.calls)")
        #expect(result.job.stderr.contains("flaky") && result.job.stderr.contains("AppTests/Outer/bad()"), "\(result.job.stderr)")
        #expect(fixture.records.last?.pool == "tests" && fixture.records.last?.exit == 0)
        let kept = try String(contentsOf: bundle.appending(path: "summary.json"), encoding: .utf8)
        #expect(kept == Self.summary(passed: false), "the caller's bundle stays the first run's")
    }

    /// `xcodebuild` refuses an existing `-resultBundlePath` (64): that bundle is an earlier run's.
    @Test func anEarlierRunsBundleIsNotThisRuns() async throws {
        let fixture = try Fixture()
        let bundle = try fixture.box.makeDir("old.xcresult")
        try Data(Self.summary(passed: false).utf8).write(to: bundle.appending(path: "summary.json"))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: bundle.path)
        try fixture.set("early.1", "64")
        try fixture.set("summary.2", Self.summary(passed: true))
        try fixture.set("tests.2", Self.passedTests)
        let result = try await fixture.run("xcodebuild", Self.xcodeTest + ["-resultBundlePath", bundle.path], env: Self.on)
        #expect(result.status == 64, "\(result.job.stderr)")
        #expect(fixture.calls.count == 1, "\(fixture.calls)")
    }

    /// A bundle only found in DerivedData may be another run's: never enough to turn a failure into a pass.
    @Test func aBundleFoundInDerivedDataIsNoGroundForARerun() async throws {
        let fixture = try Fixture()
        let bundle = try fixture.box.makeDir("dd/Logs/Test/Other.xcresult")
        try Data(Self.summary(passed: false).utf8).write(to: bundle.appending(path: "summary.json"))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: bundle.path)
        try fixture.set("status.1", "70")
        let derived = ["-derivedDataPath", fixture.box.dir.appending(path: "dd").path]
        let result = try await fixture.run("xcodebuild", Self.xcodeTest + derived, env: Self.on)
        #expect(result.status == 70, "\(result.job.stderr)")
        #expect(fixture.calls.count == 1, "\(fixture.calls)")
        #expect(result.job.stderr.contains("-resultBundlePath"), "\(result.job.stderr)")
    }

    /// A relaunched host may not be in the bundle: the output says it.
    @Test func aRelaunchedHostIsNotRunAgain() async throws {
        let fixture = try Fixture()
        try fixture.set("out.1", "Restarting after unexpected exit, crash, or test timeout in A.b()\n")
        try fixture.set("status.1", "65")
        try fixture.set("summary.1", Self.summary(passed: false))
        let result = try await fixture.run("xcodebuild", Self.xcodeTest + ["-resultBundlePath", fixture.box.dir.appending(path: "a.xcresult").path], env: Self.on)
        #expect(result.status == 65, "\(result.job.stderr)")
        #expect(fixture.calls.count == 1, "\(fixture.calls)")
    }

    @Test func anUnreadableBundleIsNotRunAgain() async throws {
        let fixture = try Fixture()
        try fixture.set("status.1", "65")
        try fixture.set("summary.1", "not json")
        let result = try await fixture.run("xcodebuild", Self.xcodeTest + ["-resultBundlePath", fixture.box.dir.appending(path: "a.xcresult").path], env: Self.on)
        #expect(result.status == 65, "\(result.job.stderr)")
        #expect(fixture.calls.count == 1 && result.job.stderr.contains("can't be read"), "\(result.job.stderr)")
    }

    /// The first run's failure is known: a rerun that got no slot or hung doesn't hide it behind 75 or 124.
    @Test(arguments: ["75", "124"]) func aRerunThatCouldNotFinishKeepsTheFailure(status: String) async throws {
        let fixture = try Fixture()
        try fixture.set("out.1", Self.failedOutput)
        try fixture.set("status.1", "1")
        try fixture.set("stream.1", Self.stream(failed: true))
        try fixture.set("status.2", status)
        let result = try await fixture.run("swift", ["test"], env: Self.on)
        #expect(result.status == 1, "\(result.job.stderr)")
        #expect(fixture.calls.count == 2)
        #expect(result.job.stderr.contains("exit \(status)"), "\(result.job.stderr)")
    }

    /// On a terminal the output isn't captured, so the failed targets are unknown.
    @Test func aRunOnATerminalIsNotRunAgain() async throws {
        let fixture = try Fixture()
        try fixture.set("status.1", "1")
        try fixture.set("stream.1", Self.stream(failed: true))
        let (job, _, status) = try fixture.box.launchOnTerminal(["shim", "swift", "--", "test"], env: fixture.environment(Self.on))
        _ = await job.wait()
        #expect(try String(contentsOf: status, encoding: .utf8) == "1\n")
        #expect(fixture.calls.count == 1 && job.stdout.contains("not captured"), "\(job.stdout)")
    }

    @Test func controlCKeepsTheRecordAndLeavesNoFolder() async throws {
        let fixture = try Fixture()
        try fixture.set("blocks", "")
        let temporary = try fixture.box.makeDir("tmp")
        let (job, input, _) = try fixture.box.launchOnTerminal(
            ["shim", "swift", "--", "test"], env: fixture.environment(Self.on.merging(["TMPDIR": temporary.path + "/"]) { $1 })
        )
        let started = fixture.control.appending(path: "started").path
        #expect(await waitFor { FileManager.default.fileExists(atPath: started) })
        try input.write(contentsOf: Data([0x03]))
        _ = await job.wait()
        #expect(await waitFor { fixture.records.map(\.exit) == [130] }, "\(fixture.records.map(\.exit)) \(job.stdout)")
        let left = try FileManager.default.contentsOfDirectory(atPath: temporary.path).filter { $0.hasPrefix("xcslot-rerun") }
        #expect(left.isEmpty, "\(left)")
    }

    @Test func anXcodebuildCrashIsNotRunAgain() async throws {
        let fixture = try Fixture()
        try fixture.set("status.1", "65")
        try fixture.set("summary.1", Self.summary(passed: false, text: "Crash: App at main"))
        let result = try await fixture.run("xcodebuild", Self.xcodeTest + ["-resultBundlePath", fixture.box.dir.appending(path: "a.xcresult").path], env: Self.on)
        #expect(result.status == 65, "\(result.job.stderr)")
        #expect(fixture.calls.count == 1, "\(fixture.calls)")
    }
}
