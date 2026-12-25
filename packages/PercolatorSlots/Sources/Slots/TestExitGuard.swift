import Foundation

/// What a test run's output said, read as it streams (`OutputLog`): the facts `TestExitGuard` judges a 0 by.
public struct TestOutputFacts: Equatable, Sendable {
    /// A closing summary: Swift Testing's `Test run with N tests … passed|failed`, XCTest's `Executed N tests`, or
    /// `swift test`'s `No matching test cases were run`.
    public var summarized = false
    /// The last `[N/N] Testing …` of a parallel XCTest run, which prints no summary.
    var parallelXCTestEnded = false
    /// A Swift Testing run started and hasn't printed its summary.
    var testRunOpen = false
    /// The run said that it ended.
    public var finished: Bool { summarized || (parallelXCTestEnded && !testRunOpen) }
    /// `xcodebuild` relaunched a crashed test host (`Restarting after unexpected exit`).
    public var restarted = false
    /// `swift test`'s `No matching test cases were run`.
    public var noMatch = false
    /// Some summary counted at least one test.
    public var ranTests = false
    /// What `swift test` lists as failed (`LibTests (Swift Testing)`, `LibTests (XCTest)`), at most `maxTargets`.
    public var failedTargets: [String] = []
    /// The result bundle `xcodebuild` said it wrote.
    public var resultBundle: String?

    public init() {}

    static let maxTargets = 200

    private static let restartMarker = Array("Restarting after unexpected exit".utf8)
    private static let summaryMarkers = ["Test run with ", "Executed ", "No matching test cases were run", "] Testing ", "Test run started."].map { Array($0.utf8) }
    private static let targetMarker = Array("  - ".utf8)
    private static let bundleMarker = Array(".xcresult".utf8)

    mutating func consume(_ line: [UInt8]) {
        if !restarted, TestProgress.contains(line, Self.restartMarker) { restarted = true }
        if line.starts(with: Self.targetMarker), failedTargets.count < Self.maxTargets,
           let match = TerminalText.clean(line).wholeMatch(of: #/  - ([^ ]+ \(.*\))/#) {
            failedTargets.append(String(match.1))
        }
        if TestProgress.contains(line, Self.bundleMarker) {
            let path = TerminalText.clean(line).trimmingCharacters(in: .whitespaces)
            if path.hasPrefix("/"), path.hasSuffix(".xcresult") { resultBundle = path }
        }
        guard Self.summaryMarkers.contains(where: { TestProgress.contains(line, $0) }) else { return }
        let text = TerminalText.clean(line)
        if text.contains("No matching test cases were run") {
            summarized = true
            noMatch = true
        }
        if text.hasSuffix(" Test run started.") { testRunOpen = true }
        let swiftTesting = text.firstMatch(of: #/Test run with ([0-9]+) tests? (?:in [0-9]+ suites? )?(?:passed|failed)/#)?.1
        if swiftTesting != nil { testRunOpen = false }
        let count = swiftTesting ?? text.firstMatch(of: #/Executed ([0-9]+) tests?, with /#)?.1
        if let count {
            summarized = true
            if count.contains(where: { $0 != "0" }) { ranTests = true }
        }
        if let last = text.firstMatch(of: #/^\[([0-9]+)\/([0-9]+)\] Testing /#), last.1 == last.2 {
            parallelXCTestEnded = true
            ranTests = true
        }
    }
}

/// A queued test run that exited 0 but didn't finish (#1011, from `scripts/` #825 and #882), or whose filter matched no
/// test (#1602): its exit becomes 1 with a note. Only judged when the run's output was captured (pipes or files: never a
/// terminal); `XCSLOT_TEST_GUARD=0` opts out, `XCSLOT_ALLOW_NO_TESTS=1` only of the second.
public enum TestExitGuard {
    public static let optOutVariable = "XCSLOT_TEST_GUARD"
    public static let allowNoTestsVariable = "XCSLOT_ALLOW_NO_TESTS"

    /// The note when a 0 must be a 1, else nil. `bundleTests`: how many tests the run's result bundle holds (nil =
    /// unknown); only asked when an `xcodebuild` run named tests and its output counted none.
    public static func failure(
        command: [String], environment: [String: String], facts: TestOutputFacts, bundleTests: () -> Int? = { nil }
    ) -> String? {
        guard environment[optOutVariable] != "0", let build = BuildCommand.parse(command) else { return nil }
        let allowsNoTests = environment[allowNoTestsVariable] == "1"
        if build.tool == .swift {
            guard TestRun.isSwiftTest(build) else { return nil }
            guard facts.finished else {
                return "xcslot: swift test exited 0 without a test summary: the test process ended mid-run; exit 1 "
                    + "(\(optOutVariable)=0 to keep the 0)"
            }
            let filters = TestRun.namedTests(build)
            guard !allowsNoTests, !filters.isEmpty, facts.noMatch, !facts.ranTests else { return nil }
            return noTests("--filter", filters, tool: "swift test")
        }
        // xcodebuild (`BuildCommand` never names `xcrun`).
        guard TestRun.isXcodebuildTest(build) else { return nil }
        if facts.restarted {
            return "error: xcslot: the test host crashed and was relaunched (\"Restarting after unexpected exit\" above: the test "
                + "it names was running, not necessarily the cause); xcodebuild did not count it as a failure; exit 1 "
                + "(\(optOutVariable)=0 to keep the 0)"
        }
        let selected = TestRun.namedTests(build)
        guard !allowsNoTests, !selected.isEmpty, !facts.ranTests, bundleTests() == 0 else { return nil }
        return "error: " + noTests("-only-testing", selected, tool: "xcodebuild")
    }

    private static func noTests(_ option: String, _ names: [String], tool: String) -> String {
        let shown = names.prefix(5).joined(separator: ", ") + (names.count > 5 ? ", +\(names.count - 5) more" : "")
        return "xcslot: no test ran: \(option) \(shown) matched none (renamed or removed?), and \(tool) exits 0 for that; exit 1. "
            + "Fix the name, or set \(allowNoTestsVariable)=1 where no match is fine"
    }
}

/// Reading a build tool's arguments as a test run (`TestExitGuard`, `TestRerun`).
enum TestRun {
    /// `swift test` that runs tests: `list`, `--list-tests` and the info flags print no summary.
    static func isSwiftTest(_ build: BuildCommand) -> Bool {
        build.tool == .swift && build.arguments.first == "test" && build.arguments.dropFirst().first != "list"
            && !build.arguments.contains { $0 == "--list-tests" || $0 == "-l" || ShimPlan.swiftInfoFlags.contains($0) }
    }

    static func isXcodebuildTest(_ build: BuildCommand) -> Bool {
        build.tool == .xcodebuild && !build.arguments.contains("-enumerate-tests")
            && !Set(VMRoute.actions(build.arguments)).isDisjoint(with: ["test", "test-without-building"])
    }

    /// SwiftPM's options for other tools: their value may look like an option of `swift test`.
    static let passedOn: Set<String> = ["-Xswiftc", "-Xcc", "-Xcxx", "-Xlinker"]
    static let swiftFilters: Set<String> = ["--filter", "--specifier", "-s"]

    /// The tests the caller asked for by name. `xcodebuild`: none when a selector is a whole target: an unknown target
    /// fails by itself (70), so 0 tests mean that target is empty, not a wrong name; nor with a response file (`@<path>`).
    static func namedTests(_ build: BuildCommand) -> [String] {
        if build.tool == .swift { return values(of: swiftFilters, in: build.arguments, separator: "=") }
        let selected = values(of: ["-only-testing"], in: build.arguments, separator: ":")
        return selected.allSatisfy { $0.contains("/") && !$0.hasPrefix("@") } ? selected : []
    }

    /// The values of `options`, as the next argument or after `separator`; `--` ends them (the rest is the tests' own).
    static func values(of options: Set<String>, in arguments: [String], separator: Character) -> [String] {
        partition(arguments, dropping: options, separator: separator).values
    }

    /// `arguments` without `options` and their values, and those values.
    static func partition(
        _ arguments: [String], dropping options: Set<String>, separator: Character
    ) -> (kept: [String], values: [String]) {
        var kept: [String] = [], values: [String] = []
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            if argument == "--" {
                kept.append(argument)
                kept += rest
                break
            }
            if passedOn.contains(argument) {
                kept.append(argument)
                if let value = rest.popFirst() { kept.append(value) }
            } else if options.contains(argument) {
                if let value = rest.popFirst() { values.append(value) }
            } else if let split = argument.firstIndex(of: separator), options.contains(String(argument[..<split])) {
                values.append(String(argument[argument.index(after: split)...]))
            } else {
                kept.append(argument)
            }
        }
        return (kept, values)
    }
}
