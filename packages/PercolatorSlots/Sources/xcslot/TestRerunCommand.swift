import Foundation
import Slots
import SlotsClient

/// Runs a shimmed test command and, when asked to, its failed suites once more (`TestRerun`) and reports what ran
/// (`TestReport`). Each run is an `xcslot run` of
/// its own: own ticket (the rerun waits its turn), label, watchdog and history record.
struct TestRerunCommand {
    let environment: [String: String]
    let dispositions: SignalDispositions

    /// The exit status; nil = neither wanted: run `command` as usual. `label`: the first run's.
    func execute(_ command: [String], pool: String, weight: String, label: String?) -> Int32? {
        let decision = TestRerun.decide(command: command, environment: environment)
        let asked = TestRerun.askedBy(environment)
        if case .unsupported(let option) = decision {
            Console.error("xcslot: \(asked) ignored: it doesn't work with \(option)")
            return nil
        }
        guard decision != .no, let xcslot = ShimsCommand.runningExecutable() else { return nil }
        let folder = FileManager.default.temporaryDirectory.appending(path: "xcslot-rerun-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            Console.error("xcslot: \(asked) ignored: \(error.localizedDescription)")
            return nil
        }
        // The terminal's Ctrl-C goes on to our own group last: after the record and the folder.
        var interrupted: Int32?
        defer {
            try? FileManager.default.removeItem(at: folder)
            if let interrupted { ChildProcess.propagateTerminalSignal(interrupted) }
        }

        func run(_ step: [String], label: String?, name: String, rerunOf: String?) -> (status: Int32, report: RunReport?) {
            var child = environment
            child[TestRerun.linkVariable] = rerunOf
            let file = folder.appending(path: "\(name).json")
            child[RunReport.variable] = file.path
            child[TestReport.variable] = nil
            let outcome = VMTestCommand.supervised(
                [xcslot, "run", "--pool", pool, "--weight", weight] + (label.map { ["--label", $0] } ?? []) + ["--"] + step,
                environment: child, dispositions: dispositions
            )
            let report = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(RunReport.self, from: $0) }
            interrupted = outcome.cooperativeSignal
            return (outcome.status, report)
        }

        var report = TestReport(tool: decision == .swift ? "swift" : "xcodebuild", label: label)
        let status = judge(command, decision: decision, label: label, folder: folder, report: &report, run: run)
        report.exit = status
        if let path = TestReport.path(environment) {
            do {
                try report.append(to: path)
            } catch {
                Console.error("xcslot: \(TestReport.variable) not written: \(error.localizedDescription)")
            }
        }
        return status
    }

    private typealias Run = (_ step: [String], _ label: String?, _ name: String, _ rerunOf: String?) -> (status: Int32, report: RunReport?)

    /// Runs `command`, and its failed suites again when asked to; says in `report` what they prove. The exit status.
    private func judge(
        _ command: [String], decision: TestRerun.Decision, label: String?, folder: URL, report: inout TestReport, run: Run
    ) -> Int32 {
        let stream = folder.appending(path: "first.jsonl"), again = folder.appending(path: "second.jsonl")
        let first = run(decision == .swift ? TestRerun.swift(command, stream: stream.path) : command, label, "first", nil)
        var firstRecord = first.report?.record
        defer { append(firstRecord) }
        guard first.status != 0 else {
            let status = decision == .swift ? judgeSwiftPass(stream, report: &report) : judgeXcodebuildPass(first.report, report: &report)
            firstRecord?.exit = status
            return status
        }
        report.refuse("exit \(first.status)")
        // Never after a hang (124), a full queue (75), a command that couldn't start (126, 127) or a signal (128+n).
        guard first.status > 0, first.status < 128, ![ExitCode.gaveUp, ExitCode.hung, ExitCode.notFound, ExitCode.notExecutable].contains(first.status)
        else { return first.status }

        let failures: TestEvidence
        do {
            failures = try decision == .swift ? Self.swiftFailures(stream, report: first.report) : xcodebuildFailures(first.report)
            report.testCount = failures.testCount
            report.failedTests = failures.failedNames
            guard TestRerun.isOn(environment) else {
                report.refuse("tests failed")
                return first.status
            }
            try TestRerun.check(failures)
        } catch {
            report.refuse(error.reason)
            if TestRerun.isOn(environment) { Console.error("xcslot: failed tests not run again (\(TestRerun.variable)): \(error.reason)") }
            return first.status
        }
        let firstJob = firstRecord.map { "\($0.pool):\($0.seq)" }
        // For who shows the first run (#1615). Never in the way: without it that one stays a failure.
        let mark = firstRecord.flatMap { try? TimelineStore(root: SlotStore.defaultRoot(environment: environment)).beginRerun(of: $0) }
        var passed = false
        defer { mark?.end(RerunVerdict(passed: passed)) }
        append(firstRecord)  // before the second run, which may wait long
        firstRecord = nil
        let count = failures.suites.count
        Console.error("xcslot: running \(count) failed suite\(count == 1 ? "" : "s") again (\(TestRerun.variable))")
        let bundle = folder.appending(path: "second.xcresult")
        let retry = decision == .swift ? TestRerun.swift(command, stream: again.path, suites: failures.suites)
            : TestRerun.xcodebuild(command, suites: failures.suites, bundle: bundle.path)
        let second = run(retry, Self.label(retry), "second", firstJob)
        var record = second.report?.record
        defer { append(record) }
        guard second.status == 0 else {
            report.refuse("the second run of the failed suites failed too, with exit \(second.status)")
            if second.status >= 128 { return second.status }
            Console.error("xcslot: the second run of the failed suites failed too, with exit \(second.status) (\(TestRerun.variable))")
            return first.status
        }
        if second.report?.restarted == true {
            report.refuse("the test host crashed and was relaunched in the second run")
            Console.error("xcslot: the test host crashed and was relaunched in the second run, so the failure stands (\(TestRerun.variable))")
            return first.status
        }
        let proof = decision == .swift ? Self.events(again) : bundleEvidence(TestBundle(path: bundle.path, environment: environment))
        guard proof?.proves(failures) == true else {
            report.refuse("the second run doesn't show every failed test passing")
            Console.error("xcslot: the second run exited 0 but doesn't show every failed test passing, so the failure stands (\(TestRerun.variable))")
            return first.status
        }
        passed = true
        let names = failures.failedNames
        record?.flakyTests = Array(names.prefix(FailedTests.maxNames))
        record?.flakyTestCount = names.count
        report.flakyTests = names
        if decision == .xcodebuild, first.report?.restarted == nil || second.report?.restarted == nil {
            report.refuse(Self.relaunchUnknown)
        } else {
            report.prove()
        }
        Console.error("xcslot: flaky: failed, then passed when run again: \(names.joined(separator: ", "))")
        return 0
    }

    /// A first run that exited 0. `swift test` also exits 0 when one of several test targets ended mid-run: that is a 1 here,
    /// where the event stream shows it (`TestExitGuard` only sees that some target finished).
    private func judgeSwiftPass(_ stream: URL, report: inout TestReport) -> Int32 {
        do throws(TestEvidenceError) {
            guard let data = try? Data(contentsOf: stream), !data.isEmpty else { throw TestEvidenceError(reason: "no test ran") }
            let evidence = try TestEvidence.swiftEvents(data)
            report.testCount = evidence.testCount
            report.failedTests = evidence.failedNames
            if !evidence.failed.isEmpty { throw TestEvidenceError(reason: "exit 0 with failed tests") }
            if evidence.testCount == 0 { throw TestEvidenceError(reason: "no test ran") }
            report.prove()
        } catch {
            report.refuse(error.reason)
            if error.unfinished, environment[TestExitGuard.optOutVariable] != "0" {
                Console.error("xcslot: swift test exited 0, but \(error.reason); exit 1 (\(TestExitGuard.optOutVariable)=0 to keep the 0)")
                return ExitCode.failure
            }
        }
        return 0
    }

    /// Only the output says that a crashed test host was relaunched: the bundle can still say "Passed".
    private static let relaunchUnknown = "the run's output was not captured (a terminal, or no queue), so a crash may be hidden"

    private func judgeXcodebuildPass(_ run: RunReport?, report: inout TestReport) -> Int32 {
        guard TestReport.path(environment) != nil else { return 0 }  // reading the bundle takes a second
        guard let restarted = run?.restarted else {
            report.refuse(Self.relaunchUnknown)
            return 0
        }
        if restarted {
            report.refuse("the test host crashed and was relaunched")
        } else if let path = run?.resultBundle, let summary = TestBundle(path: path, environment: environment).summary() {
            report.testCount = summary.testCount
            if !summary.passed {
                report.refuse("its result bundle doesn't say that the run passed")
            } else if summary.testCount == 0 {
                report.refuse("no test ran")
            } else {
                report.prove()
            }
        } else {
            report.refuse("its result bundle was not found or can't be read; pass -resultBundlePath")
        }
        return 0
    }

    // MARK: Evidence

    private static func events(_ stream: URL) -> TestEvidence? {
        (try? Data(contentsOf: stream)).flatMap { try? TestEvidence.swiftEvents($0) }
    }

    private static func swiftFailures(_ stream: URL, report: RunReport?) throws(TestEvidenceError) -> TestEvidence {
        guard let targets = report?.failedTargets else {
            throw TestEvidenceError(reason: "the run's output was not captured (a terminal, or no queue)")
        }
        guard let data = try? Data(contentsOf: stream), !data.isEmpty else { throw TestEvidenceError(reason: "no test ran") }
        let evidence = try TestEvidence.swiftEvents(data)
        guard !targets.isEmpty else { throw TestEvidenceError(reason: "swift test lists no failed target") }
        if let target = evidence.unexplained(targets) {
            throw TestEvidenceError(reason: "nothing says which tests of \(target) failed")
        }
        return evidence
    }

    private func xcodebuildFailures(_ report: RunReport?) throws(TestEvidenceError) -> TestEvidence {
        if report?.restarted == true { throw TestEvidenceError(reason: "the test host crashed and was relaunched") }
        guard let path = report?.resultBundle else {
            throw TestEvidenceError(reason: "its result bundle was not found; with -quiet, pass -resultBundlePath")
        }
        guard let summary = TestBundle(path: path, environment: environment).summary() else {
            throw TestEvidenceError(reason: "its result bundle can't be read")
        }
        return try summary.failures()
    }

    private func bundleEvidence(_ bundle: TestBundle) -> TestEvidence? {
        guard let summary = bundle.summary(), let tests = bundle.tests() else { return nil }
        return tests.evidence(summary)
    }

    private func append(_ record: RunRecord?) {
        guard let record else { return }
        try? SlotStore(root: SlotStore.defaultRoot(environment: environment)).history.append(record)
    }

    static func label(_ command: [String]) -> String? {
        let directory = Paths.currentDirectory
        return ShimLabel.make(command: command, directory: directory.path, root: WorkspaceIdentity.detect(from: directory).worktree)
    }
}
