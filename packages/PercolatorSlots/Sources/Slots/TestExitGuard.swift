import Foundation

/// What a test run's output said, read as it streams (`OutputLog`): the facts `TestExitGuard` judges a 0 by.
public struct TestOutputFacts: Equatable, Sendable {
    /// A closing summary: Swift Testing's `Test run with N tests … passed|failed`, XCTest's `Executed N tests`, or
    /// `swift test`'s `No matching test cases were run`.
    public var summarized = false
    /// `xcodebuild` relaunched a crashed test host (`Restarting after unexpected exit`).
    public var restarted = false

    public init() {}

    private static let restartMarker = Array("Restarting after unexpected exit".utf8)
    private static let summaryMarkers = ["Test run with ", "Executed ", "No matching test cases were run"].map { Array($0.utf8) }

    mutating func consume(_ line: [UInt8]) {
        if !restarted, TestProgress.contains(line, Self.restartMarker) { restarted = true }
        guard !summarized, Self.summaryMarkers.contains(where: { TestProgress.contains(line, $0) }) else { return }
        let text = TerminalText.clean(line)
        summarized = text.contains(#/Test run with [0-9]+ tests? (in [0-9]+ suites? )?(passed|failed)|Executed [0-9]+ tests?, with /#)
            || text.contains("No matching test cases were run")
    }
}

/// A queued test run that exited 0 but didn't finish (#1011, from `scripts/` #825 and #882): its exit becomes 1 with a
/// note. Only judged when the run's output was captured (pipes or files: never a terminal); `XCSLOT_TEST_GUARD=0` opts out.
public enum TestExitGuard {
    public static let optOutVariable = "XCSLOT_TEST_GUARD"

    /// The note when a 0 must be a 1, else nil.
    public static func failure(command: [String], environment: [String: String], facts: TestOutputFacts) -> String? {
        guard environment[optOutVariable] != "0", let build = BuildCommand.parse(command) else { return nil }
        if build.tool == .swift {
            // `swift test list`, `--list-tests` and the info flags print no summary.
            guard build.arguments.first == "test", build.arguments.dropFirst().first != "list",
                  !build.arguments.contains(where: { $0 == "--list-tests" || $0 == "-l" || ShimPlan.swiftInfoFlags.contains($0) }),
                  !facts.summarized else { return nil }
            return "xcslot: swift test exited 0 without a test summary: the test process ended mid-run; exit 1 "
                + "(\(optOutVariable)=0 to keep the 0)"
        }
        // xcodebuild (`BuildCommand` never names `xcrun`).
        guard !Set(VMRoute.actions(build.arguments)).isDisjoint(with: ["test", "test-without-building"]), facts.restarted
        else { return nil }
        return "error: xcslot: the test host crashed and was relaunched (\"Restarting after unexpected exit\" above: the test "
            + "it names was running, not necessarily the cause); xcodebuild did not count it as a failure; exit 1 "
            + "(\(optOutVariable)=0 to keep the 0)"
    }
}
