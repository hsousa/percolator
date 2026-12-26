import Foundation

/// The shims' opt-in second run of failed suites (#1602, `XCSLOT_RERUN_FAILED=1`), the pure part: which runs, with which
/// arguments. It turns a failure into a pass only on evidence (`TestEvidence`): the first run finished, every failure belongs
/// to a test, at most `maxSuites` suites failed, and each failed test then ran and passed. I/O: `TestRerunCommand`.
public enum TestRerun {
    public static let variable = "XCSLOT_RERUN_FAILED"
    /// Set by the shim on the second run's `xcslot run`: the first run's `<pool>:<seq>` (#1615), for its timeline; stripped from
    /// every child.
    public static let linkVariable = "XCSLOT_RERUN_OF"
    /// More failed suites are no flake.
    public static let maxSuites = 10

    public enum Decision: Equatable, Sendable {
        /// Not a test run, or neither a second run nor a report asked for.
        case no
        /// Asked for, but a second run would replace or confuse what this option writes or repeats.
        case unsupported(option: String)
        case swift, xcodebuild
    }

    static let swiftBlockers = [
        "--event-stream-output-path", "--experimental-event-stream-output", "--xunit-output", "--enable-code-coverage", "--attachments-path",
        "--maximum-repetitions", "--repeat-until",
    ]
    static let xcodebuildBlockers = ["-retry-tests-on-failure", "-run-tests-until-failure", "-test-iterations", "-resultStreamPath"]

    /// Whether failed suites run again; else a run is only reported (`TestReport`).
    public static func isOn(_ environment: [String: String]) -> Bool { environment[variable] == "1" }

    /// The variables that ask for this, for notes.
    public static func askedBy(_ environment: [String: String]) -> String {
        [isOn(environment) ? variable : nil, TestReport.path(environment) == nil ? nil : TestReport.variable].compactMap(\.self).joined(separator: ", ")
    }

    public static func decide(command: [String], environment: [String: String]) -> Decision {
        // Inside a slot the outer run decides (and a second ticket would nest).
        guard isOn(environment) || TestReport.path(environment) != nil, environment["XCSLOT_DISABLE"] != "1", (environment["XCSLOT_TICKET"] ?? "").isEmpty,
              (environment["XCSLOT_HELD"] ?? "").isEmpty, let build = BuildCommand.parse(command) else { return .no }
        if TestRun.isSwiftTest(build) {
            let own = build.arguments.prefix { $0 != "--" }
            let blocker = swiftBlockers.first { name in own.contains { $0 == name || $0.hasPrefix(name + "=") } }
            return blocker.map { .unsupported(option: $0) } ?? .swift
        }
        guard TestRun.isXcodebuildTest(build) else { return .no }
        if let blocker = xcodebuildBlockers.first(where: build.arguments.contains) { return .unsupported(option: blocker) }
        // A bundle lists a test once per destination: its failures don't add up.
        guard build.arguments.count(where: { $0 == "-destination" }) <= 1 else { return .unsupported(option: "-destination (more than one)") }
        return .xcodebuild
    }

    /// `command` writing its event stream to `stream`; with `suites`, only those.
    public static func swift(_ command: [String], stream: String, suites: [String]? = nil) -> [String] {
        guard let build = BuildCommand.parse(command) else { return command }
        var arguments = build.arguments
        if let suites {
            arguments = TestRun.partition(arguments, dropping: TestRun.swiftFilters, separator: "=").kept
            arguments.insert(contentsOf: ["--filter", suites.joined(separator: "|")], at: 1)
        }
        arguments.insert(contentsOf: ["--event-stream-output-path", stream], at: 1)
        return Array(command[0...build.index]) + arguments
    }

    /// `command` with only `suites` and its own result bundle (the caller's stays the first run's).
    public static func xcodebuild(_ command: [String], suites: [String], bundle: String) -> [String] {
        guard let build = BuildCommand.parse(command) else { return command }
        let kept = TestRun.partition(build.arguments, dropping: ["-only-testing"], separator: ":").kept
        return Array(command[0...build.index]) + suites.map { "-only-testing:\($0)" } + ["-resultBundlePath", bundle]
            + TestRun.partition(kept, dropping: ["-resultBundlePath"], separator: ":").kept
    }

    /// Whether to run `evidence`'s suites again: throws the reason not to.
    public static func check(_ evidence: TestEvidence) throws(TestEvidenceError) {
        guard !evidence.suites.isEmpty else { throw TestEvidenceError(reason: "no test failed: the run itself did") }
        guard evidence.suites.count <= maxSuites else {
            throw TestEvidenceError(reason: "\(evidence.suites.count) suites failed, more than \(maxSuites) are no flake")
        }
    }
}

/// What `xcslot run` tells the `xcslot shim` that started it (#1602), as JSON in the file `variable` names (stripped from the
/// tool's environment). The shim then appends `record` to the history itself, once it knows whether the run showed a flake.
public struct RunReport: Codable, Sendable {
    public static let variable = "XCSLOT_RUN_REPORT"

    public var record: RunRecord
    /// `TestOutputFacts.failedTargets`; nil = the output wasn't captured.
    public var failedTargets: [String]?
    /// `TestOutputFacts.restarted`, over all of the output, not only its kept end; nil = it wasn't all captured.
    public var restarted: Bool?
    /// The `xcodebuild` run's result bundle, when it is surely this run's.
    public var resultBundle: String?

    public init(record: RunRecord, failedTargets: [String]?, restarted: Bool?, resultBundle: String?) {
        self.record = record
        self.failedTargets = failedTargets
        self.restarted = restarted
        self.resultBundle = resultBundle
    }
}
