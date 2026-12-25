import Foundation
import Slots
import SlotsClient

/// Runs a shimmed test command and, when asked to (`TestRerun`), its failed suites once more. Each run is an `xcslot run` of
/// its own: own ticket (the rerun waits its turn), label, watchdog and history record.
struct TestRerunCommand {
    let environment: [String: String]
    let dispositions: SignalDispositions

    /// The exit status; nil = no rerun wanted: run `command` as usual. `label`: the first run's.
    func execute(_ command: [String], pool: String, weight: String, label: String?) -> Int32? {
        let decision = TestRerun.decide(command: command, environment: environment)
        if case .unsupported(let option) = decision {
            Console.error("xcslot: \(TestRerun.variable) ignored: it doesn't work with \(option)")
            return nil
        }
        guard decision != .no, let xcslot = ShimsCommand.runningExecutable() else { return nil }
        let folder = FileManager.default.temporaryDirectory.appending(path: "xcslot-rerun-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            Console.error("xcslot: \(TestRerun.variable) ignored: \(error.localizedDescription)")
            return nil
        }
        // The terminal's Ctrl-C goes on to our own group last: after the record and the folder.
        var interrupted: Int32?
        defer {
            try? FileManager.default.removeItem(at: folder)
            if let interrupted { ChildProcess.propagateTerminalSignal(interrupted) }
        }

        func run(_ step: [String], label: String?, name: String) -> (status: Int32, report: RunReport?) {
            var child = environment
            let file = folder.appending(path: "\(name).json")
            child[RunReport.variable] = file.path
            let outcome = VMTestCommand.supervised(
                [xcslot, "run", "--pool", pool, "--weight", weight] + (label.map { ["--label", $0] } ?? []) + ["--"] + step,
                environment: child, dispositions: dispositions
            )
            let report = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(RunReport.self, from: $0) }
            interrupted = outcome.cooperativeSignal
            return (outcome.status, report)
        }

        let stream = folder.appending(path: "first.jsonl"), again = folder.appending(path: "second.jsonl")
        let first = run(decision == .swift ? TestRerun.swift(command, stream: stream.path) : command, label: label, name: "first")
        append(first.report?.record)
        // Never after a hang (124), a full queue (75), a command that couldn't start (126, 127) or a signal (128+n).
        guard first.status > 0, first.status < 128, ![ExitCode.gaveUp, ExitCode.hung, ExitCode.notFound, ExitCode.notExecutable].contains(first.status)
        else { return first.status }

        let failures: TestEvidence
        do {
            failures = try decision == .swift ? Self.swiftFailures(stream, report: first.report) : xcodebuildFailures(first.report)
            try TestRerun.check(failures)
        } catch {
            Console.error("xcslot: failed tests not run again (\(TestRerun.variable)): \(error.reason)")
            return first.status
        }
        let count = failures.suites.count
        Console.error("xcslot: running \(count) failed suite\(count == 1 ? "" : "s") again (\(TestRerun.variable))")
        let bundle = folder.appending(path: "second.xcresult")
        let retry = decision == .swift ? TestRerun.swift(command, stream: again.path, suites: failures.suites)
            : TestRerun.xcodebuild(command, suites: failures.suites, bundle: bundle.path)
        let second = run(retry, label: Self.label(retry), name: "second")
        var record = second.report?.record
        defer { append(record) }
        guard second.status == 0 else {
            if second.status >= 128 { return second.status }
            Console.error("xcslot: the second run of the failed suites failed too, with exit \(second.status) (\(TestRerun.variable))")
            return first.status
        }
        let proof = decision == .swift ? Self.events(again) : bundleEvidence(TestBundle(path: bundle.path, environment: environment))
        guard proof?.proves(failures) == true else {
            Console.error("xcslot: the second run exited 0 but doesn't show every failed test passing, so the failure stands (\(TestRerun.variable))")
            return first.status
        }
        let names = failures.failedNames
        record?.flakyTests = Array(names.prefix(FailedTests.maxNames))
        record?.flakyTestCount = names.count
        Console.error("xcslot: flaky: failed, then passed when run again: \(names.joined(separator: ", "))")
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
