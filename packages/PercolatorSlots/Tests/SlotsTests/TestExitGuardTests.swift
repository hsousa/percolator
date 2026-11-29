import Foundation
@testable import Slots
import Testing

@Suite(.timeLimit(.minutes(1))) struct TestExitGuardTests {
    static func facts(_ lines: [String]) -> TestOutputFacts {
        var log = OutputLog()
        log.feed(Array(lines.map { $0 + "\n" }.joined().utf8))
        return log.summary().testFacts
    }

    /// By index: a summary line printed as a test argument reads as a run's own summary to output parsers (xcsift).
    static let summaries = [
        "✔ Test run with 12 tests in 3 suites passed after 1.2 seconds.",
        "✘ Test run with 1 test failed after 0.1 seconds with 1 issue.",
        "Test run with 0 tests passed after 0.001 seconds.",
        "Executed 4 tests, with 0 failures (0 unexpected) in 0.5 (0.6) seconds",
        "error: No matching test cases were run",
    ]

    @Test(arguments: summaries.indices)
    func aSummaryLineCounts(index: Int) {
        #expect(Self.facts(["Building…", Self.summaries[index]]).summarized)
    }

    @Test func noSummaryNoRestart() {
        let facts = Self.facts(["Build complete!", "◇ Test a() started."])
        #expect(!facts.summarized && !facts.restarted)
    }

    @Test func aRelaunchIsSeenAnywhere() {
        var log = OutputLog(maxLines: 2)
        log.feed(Array("Restarting after unexpected exit, crash, or test timeout in X\n".utf8))
        for index in 0..<10 { log.feed(Array("line \(index)\n".utf8)) }
        #expect(log.summary().testFacts.restarted)
    }

    @Test func aSwiftTestThatEndedWithoutASummaryFails() throws {
        let note = try #require(TestExitGuard.failure(command: ["/usr/bin/swift", "test", "--filter", "A"], environment: [:],
                                                      facts: TestOutputFacts()))
        #expect(note.hasPrefix("xcslot: swift test exited 0 without a test summary"), "\(note)")
    }

    @Test func aSwiftTestWithASummaryPasses() {
        var facts = TestOutputFacts()
        facts.summarized = true
        #expect(TestExitGuard.failure(command: ["swift", "test"], environment: [:], facts: facts) == nil)
    }

    @Test(arguments: [["xcodebuild", "test", "-scheme", "A"], ["xcrun", "xcodebuild", "test-without-building", "-scheme", "A"]])
    func anXcodebuildRunThatRelaunchedTheHostFails(command: [String]) throws {
        var facts = TestOutputFacts()
        facts.summarized = true
        facts.restarted = true
        let note = try #require(TestExitGuard.failure(command: command, environment: [:], facts: facts))
        #expect(note.contains("Restarting after unexpected exit"), "\(note)")
    }

    /// xcodebuild's own exit is trusted for a missing summary (parallel testing prints none).
    @Test func anXcodebuildRunWithoutASummaryPasses() {
        #expect(TestExitGuard.failure(command: ["xcodebuild", "test"], environment: [:], facts: TestOutputFacts()) == nil)
    }

    @Test(arguments: [
        ["swift", "build"], ["swift", "test", "--list-tests"], ["swift", "test", "list"], ["swift", "test", "--help"], ["swift", "test", "--show-codecov-path"], ["swift", "build", "--show-bin-path"],
        ["xcodebuild", "build"], ["xcodebuild", "build-for-testing"], ["sh", "-c", "swift test"],
    ])
    func otherCommandsAreLeftAlone(command: [String]) {
        var facts = TestOutputFacts()
        facts.restarted = true
        #expect(TestExitGuard.failure(command: command, environment: [:], facts: facts) == nil)
    }

    @Test func theOptOutLeavesEveryRunAlone() {
        var facts = TestOutputFacts()
        facts.restarted = true
        let off = ["XCSLOT_TEST_GUARD": "0"]
        #expect(TestExitGuard.failure(command: ["swift", "test"], environment: off, facts: TestOutputFacts()) == nil)
        #expect(TestExitGuard.failure(command: ["xcodebuild", "test"], environment: off, facts: facts) == nil)
    }
}
