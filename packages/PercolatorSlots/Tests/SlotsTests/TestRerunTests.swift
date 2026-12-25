import Foundation
@testable import Slots
import Testing

/// The pure part of #1602: what a run's records say, what is selected again, and when a filter without a match fails.
@Suite(.timeLimit(.minutes(1))) struct TestRerunTests {
    static func event(_ kind: String, _ id: String? = nil, issue: String? = nil) -> String {
        #"{"kind":"event","payload":{"kind":"\#(kind)""# + (id.map { #","testID":"\#($0)""# } ?? "") + (issue.map { #","issue":\#($0)"# } ?? "") + "}}"
    }
    static func test(_ id: String, _ name: String, kind: String = "function") -> String {
        #"{"kind":"test","payload":{"id":"\#(id)","kind":"\#(kind)","name":"\#(name)"}}"#
    }
    static func evidence(_ lines: [String]) throws -> TestEvidence { try TestEvidence.swiftEvents(Data((lines.joined(separator: "\n") + "\n").utf8)) }
    static let failure = #"{"isFailure":true,"isKnown":false}"#

    // MARK: Event stream

    @Test func aFailedTestSelectsItsSuiteAndOneOutsideASuiteItself() throws {
        let inner = "T.Outer/Inner/bad(_:)/t.swift:7:4", free = "T.free()/t.swift:1:2", suite = "T.Whole"
        let evidence = try Self.evidence([
            Self.test(inner, "bad(_:)"), Self.test(free, "free()"), Self.test(suite, "Whole", kind: "suite"), Self.event("runStarted"),
            Self.event("issueRecorded", inner, issue: Self.failure), Self.event("issueRecorded", free, issue: #"{"isKnown":false}"#),
            Self.event("issueRecorded", suite, issue: Self.failure), Self.event("runEnded"),
        ])
        #expect(evidence.failed == [inner, suite, free])
        #expect(evidence.suites == [#"^T\.Outer\/Inner\/"#, #"^T\.Whole\/"#, #"^T\.free\(\)\/"#])
        #expect(evidence.failedNames == ["T.Outer/Inner/bad(_:)", "T.Whole", "T.free()"])
        for (pattern, id) in zip(evidence.suites, [inner, suite + "/", free]) {
            #expect(try Regex(pattern).firstMatch(in: id) != nil)
        }
    }

    @Test func knownIssuesAndWarningsAreNoFailures() throws {
        let id = "T.a()/t.swift:1:2"
        let evidence = try Self.evidence([
            Self.test(id, "a()"), Self.event("runStarted"), Self.event("issueRecorded", id, issue: #"{"isFailure":false,"isKnown":true}"#),
            Self.event("issueRecorded", id, issue: #"{"isKnown":true}"#), Self.event("testEnded", id), Self.event("runEnded"),
        ])
        #expect(evidence.failed.isEmpty)
        #expect(!evidence.proves(evidence), "nothing failed first: nothing to prove")
    }

    @Test(arguments: [
        [], [event("runStarted")], [event("runStarted"), event("runEnded"), event("runStarted")],
        [event("runStarted"), event("issueRecorded", issue: failure), event("runEnded")],
        [event("runStarted"), event("issueRecorded", "T.unlisted()/t.swift:1:1", issue: failure), event("runEnded")],
        [event("runStarted"), event("runEnded"), #"{"kind":"#],
    ]) func aStreamThatHidesSomethingIsRefused(lines: [String]) {
        #expect(throws: TestEvidenceError.self) { try Self.evidence(lines) }
    }

    /// Swift 6.4 posts `testEnded` for a cancelled test too.
    @Test(arguments: ["testCancelled", "testCaseCancelled", "testSkipped"]) func aCancelledTestDidNotRun(event: String) throws {
        let id = "T.a()/t.swift:1:2"
        let evidence = try Self.evidence([
            Self.test(id, "a()"), Self.event("runStarted"), Self.event(event, id), Self.event("testEnded", id), Self.event("runEnded"),
        ])
        #expect(!evidence.proves(TestEvidence(failed: [id])))
    }

    @Test func onlyTestsThatRanAreCounted() throws {
        let ids = ["T.S/a()/t.swift:1:2", "T.S/b()/t.swift:2:2", "T.S/c()/t.swift:3:2"]
        let evidence = try Self.evidence(ids.map { Self.test($0, "x()") } + [
            Self.test("T.S", "S", kind: "suite"), Self.event("runStarted"), Self.event("testEnded", ids[0]), Self.event("testSkipped", ids[1]),
            Self.event("testCancelled", ids[2]), Self.event("testEnded", ids[2]), Self.event("testEnded", "T.S"), Self.event("runEnded"),
        ])
        #expect(evidence.testCount == 1)
    }

    /// Only a target that started and never ended makes an exit 0 a failure; other missing evidence proves nothing.
    @Test func onlyAStartedTargetCanBeUnfinished() {
        func unfinished(_ lines: [String]) -> Bool? {
            do { _ = try Self.evidence(lines) } catch { return (error as? TestEvidenceError)?.unfinished }
            return nil
        }
        #expect(unfinished([Self.event("runStarted"), Self.event("runEnded"), Self.event("runStarted")]) == true)
        #expect(unfinished([]) == false)
        #expect(unfinished([Self.event("runStarted"), Self.event("runEnded"), #"{"kind":"#]) == false)
        #expect(unfinished([Self.event("runStarted"), #"{"kind":"#]) == true, "a cut-off line doesn't hide it")
        #expect(unfinished([Self.event("runStarted"), Self.event("issueRecorded", issue: Self.failure)]) == true)
    }

    @Test func aListedTargetNeedsAFailedTestOfItsOwn() {
        let evidence = TestEvidence(failed: ["LibTests.A/a()/t.swift:1:1"])
        let testing = "LibTests (Swift Testing)"
        #expect(evidence.unexplained([testing]) == nil)
        #expect(evidence.unexplained([testing, "Lib (Swift Testing)"]) == "Lib (Swift Testing)", "a prefix isn't the target")
        #expect(evidence.unexplained([testing, "LibTests (XCTest)"]) == "LibTests (XCTest)", "the same target's XCTest failure left no event")
    }

    @Test func aSecondRunProvesOnlyWhatItRan() {
        let first = TestEvidence(failed: ["a", "b"])
        #expect(TestEvidence(ran: ["a", "b", "c"]).proves(first))
        #expect(!TestEvidence(ran: ["a"]).proves(first))
        #expect(!TestEvidence(failed: ["c"], ran: ["a", "b", "c"]).proves(first))
    }

    @Test func tenSuitesRunAgainElevenDoNot() throws {
        try TestRerun.check(TestEvidence(suites: (1...10).map(String.init)))
        for count in [0, 11] {
            #expect(throws: TestEvidenceError.self) { try TestRerun.check(TestEvidence(suites: (0..<count).map(String.init))) }
        }
    }

    // MARK: Result bundle

    static func summary(_ failures: [(target: String, test: String, text: String)], failed: Int? = nil) throws -> TestBundleSummary {
        let list = failures.map { #"{"failureText":"\#($0.text)","targetName":"\#($0.target)","testIdentifierString":"\#($0.test)"}"# }
        let json = #"{"result":"Failed","totalTestCount":9,"failedTests":\#(failed ?? failures.count),"testFailures":[\#(list.joined(separator: ","))]}"#
        return try JSONDecoder().decode(TestBundleSummary.self, from: Data(json.utf8))
    }

    @Test func aBundlesFailuresSelectTheirSuites() throws {
        let evidence = try Self.summary([("A", "Outer/Inner/bad(_:)", "x"), ("A", "Outer/Inner/worse()", "x"), ("B", "free()", "x")]).failures()
        #expect(evidence.failed == ["A/Outer/Inner/bad(_:)", "A/Outer/Inner/worse()", "B/free()"])
        #expect(evidence.suites == ["A/Outer/Inner", "B/free()"])
    }

    @Test func aCrashOrAnUnlistedFailureIsRefused() throws {
        let crash = try Self.summary([("A", "S/a()", "Crash: App at main")])
        let unlisted = try Self.summary([("A", "S/a()", "x")], failed: 2)
        let none = try Self.summary([], failed: 0)
        for summary in [crash, unlisted, none] { #expect(throws: TestEvidenceError.self) { try summary.failures() } }
    }

    @Test func aTestCountsOnlyInItsOwnTargetAndOnlyWhenItPassedEverywhere() throws {
        func node(_ type: String, _ name: String, _ result: String, _ children: String = "") -> String {
            #"{"nodeType":"\#(type)","name":"\#(name)","nodeIdentifier":"S/\#(name)","result":"\#(result)","children":[\#(children)]}"#
        }
        let first = [node("Test Case", "a()", "Passed"), node("Test Case", "b()", "Passed"), node("Test Case", "b()", "Skipped")].joined(separator: ",")
        let json = #"{"testNodes":[\#(node("Unit test bundle", "A", "Passed", first)),\#(node("UI test bundle", "B", "Passed", node("Test Case", "c()", "Expected Failure")))]}"#
        let tests = try JSONDecoder().decode(TestBundleTests.self, from: Data(json.utf8))
        let passed = try JSONDecoder().decode(TestBundleSummary.self, from: Data(#"{"result":"Passed","totalTestCount":3,"failedTests":0}"#.utf8))
        let evidence = try #require(tests.evidence(passed))
        #expect(evidence.proves(TestEvidence(failed: ["A/S/a()", "B/S/c()"])))
        for id in ["B/S/a()", "A/S/b()"] { #expect(!evidence.proves(TestEvidence(failed: [id]))) }
        #expect(tests.evidence(try Self.summary([("A", "S/a()", "x")])) == nil)
    }

    // MARK: What runs again

    @Test func onlyAnAskedForTestRunOutsideASlotIsRunAgain() {
        let on = [TestRerun.variable: "1"]
        #expect(TestRerun.decide(command: ["swift", "test"], environment: on) == .swift)
        #expect(TestRerun.decide(command: ["xcrun", "xcodebuild", "test"], environment: on) == .xcodebuild)
        #expect(TestRerun.decide(command: ["swift", "test", "--xunit-output=a.xml"], environment: on) == .unsupported(option: "--xunit-output"))
        #expect(TestRerun.decide(command: ["swift", "test", "--", "--xunit-output"], environment: on) == .swift)
        #expect(TestRerun.decide(command: ["xcodebuild", "test", "-test-iterations", "2"], environment: on) == .unsupported(option: "-test-iterations"))
        let two = ["xcodebuild", "test", "-destination", "a", "-destination", "b"]
        #expect(TestRerun.decide(command: two, environment: on) == .unsupported(option: "-destination (more than one)"))
        for option in ["--maximum-repetitions", "--repeat-until", "--attachments-path"] {
            #expect(TestRerun.decide(command: ["swift", "test", option, "x"], environment: on) == .unsupported(option: option))
        }
        #expect(TestRerun.decide(command: ["xcodebuild", "test", "-resultStreamPath", "x"], environment: on) == .unsupported(option: "-resultStreamPath"))
        for command in [["swift", "build"], ["swift", "test", "list"], ["xcodebuild", "build"], ["sh", "-c", "swift test"]] {
            #expect(TestRerun.decide(command: command, environment: on) == .no)
        }
        #expect(TestRerun.decide(command: ["swift", "test"], environment: [TestReport.variable: "/tmp/r"]) == .swift, "a report needs the same evidence")
        for environment in [[:], [TestReport.variable: ""], [TestRerun.variable: "0"], on.merging(["XCSLOT_TICKET": "xcode:1"]) { $1 }, on.merging(["XCSLOT_HELD": "xcode"]) { $1 },
                            on.merging(["XCSLOT_DISABLE": "1"]) { $1 }] {
            #expect(TestRerun.decide(command: ["swift", "test"], environment: environment) == .no)
        }
    }

    @Test func theSecondRunReplacesTheSelectionAndKeepsTheRest() {
        let swift = ["xcrun", "swift", "test", "--package-path", "p", "--filter", "A", "--filter=B", "-s", "C", "--skip", "D", "--", "--filter", "x"]
        #expect(TestRerun.swift(swift, stream: "/s", suites: ["^A", "^B"]) == [
            "xcrun", "swift", "test", "--event-stream-output-path", "/s", "--filter", "^A|^B", "--package-path", "p", "--skip", "D", "--", "--filter", "x",
        ])
        let flags = ["swift", "test", "-Xlinker", "-s", "--package-path", "p", "-Xswiftc", "--filter"]
        #expect(TestRerun.swift(flags, stream: "/s", suites: ["^A"]) == ["swift", "test", "--event-stream-output-path", "/s", "--filter", "^A"] + flags[2...])
        let xcodebuild = ["xcodebuild", "test", "-scheme", "S", "-only-testing:A", "-only-testing", "B/c", "-skip-testing:A/d", "-resultBundlePath", "mine"]
        #expect(TestRerun.xcodebuild(xcodebuild, suites: ["A/x"], bundle: "/b") == [
            "xcodebuild", "-only-testing:A/x", "-resultBundlePath", "/b", "test", "-scheme", "S", "-skip-testing:A/d",
        ])
    }

    // MARK: A filter without a match

    static func note(_ command: [String], _ lines: [String], environment: [String: String] = [:], bundle: Int? = nil) -> String? {
        TestExitGuard.failure(command: command, environment: environment, facts: TestExitGuardTests.facts(lines)) { bundle }
    }

    @Test func onlyANamedSwiftTestThatIsMissingFails() {
        let noMatch = "warning: No matching test cases were run"
        #expect(Self.note(["swift", "test", "--filter", "A"], [noMatch])?.contains("--filter A matched none") == true)
        #expect(Self.note(["swift", "test", "--filter=A"], [noMatch]) != nil)
        // Nothing named, or something ran (a test printing the same line).
        for command in [["swift", "test"], ["swift", "test", "--skip", "A"], ["swift", "test", "--disable-xctest"], ["swift", "test", "--", "--filter", "A"],
                        ["swift", "test", "-Xlinker", "-s", "--package-path", "p"]] {
            #expect(Self.note(command, [noMatch]) == nil, "\(command)")
        }
        #expect(Self.note(["swift", "test", "--filter", "A"], [noMatch, TestExitGuardTests.summaries[0]]) == nil)
        #expect(Self.note(["swift", "test", "--filter", "A"], [TestExitGuardTests.summaries[2]]) == nil)
    }

    @Test func onlyANamedXcodebuildTestThatIsMissingFails() {
        let zero = "Executed 0 tests, with 0 failures (0 unexpected) in 0.0 (0.0) seconds"
        let named = ["xcodebuild", "test", "-scheme", "S", "-only-testing:A/Gone"]
        #expect(Self.note(named, [zero], bundle: 0)?.hasPrefix("error: xcslot: no test ran: -only-testing A/Gone") == true)
        #expect(Self.note(named, [zero], bundle: nil) == nil, "unknown isn't none")
        #expect(Self.note(named, [zero], bundle: 1) == nil)
        #expect(Self.note(named, ["Executed 1 test, with 0 failures (0 unexpected)"], bundle: 0) == nil)
        for selection in [[], ["-only-testing:A"], ["-only-testing", "A"], ["-only-testing:A/Gone", "-only-testing:B"], ["-skip-testing:A/B"],
                          ["-only-testing", "@/tmp/names.txt"], ["-only-testing:A/Gone", "-only-testing", "@/tmp/names.txt"]] {
            #expect(Self.note(["xcodebuild", "test", "-scheme", "S"] + selection, [zero], bundle: 0) == nil, "\(selection)")
        }
        #expect(Self.note(named + ["-enumerate-tests"], [zero], bundle: 0) == nil)
    }

    @Test func theNarrowOptOutKeepsTheCrashChecks() {
        let allow = [TestExitGuard.allowNoTestsVariable: "1"]
        let named = ["xcodebuild", "test", "-only-testing:A/Gone"]
        #expect(Self.note(named, [], environment: allow, bundle: 0) == nil)
        #expect(Self.note(named, ["Restarting after unexpected exit, crash, or test timeout"], environment: allow) != nil)
        #expect(Self.note(["swift", "test", "--filter", "A"], ["Building"], environment: allow) != nil)
        #expect(Self.note(named, [], environment: [TestExitGuard.optOutVariable: "0"], bundle: 0) == nil)
    }

    // MARK: Output facts and history

    @Test func theFailedTargetsAndTheBundleAreRead() {
        let facts = TestExitGuardTests.facts([
            "Note: Some test targets reported failures:", "  - BTests (XCTest)", "  - ATests (Swift Testing)", "  - not a target",
            "Test session results, code coverage, and logs:", "\t/tmp/a b/T.xcresult",
        ])
        #expect(facts.failedTargets == ["BTests (XCTest)", "ATests (Swift Testing)"])
        #expect(facts.resultBundle == "/tmp/a b/T.xcresult")
        #expect(!facts.summarized)
    }

    /// Parallel XCTest finished, the Swift Testing process after it died: still an unfinished run.
    @Test func aSwiftTestingRunThatDiedAfterParallelXCTestIsUnfinished() {
        let xctest = ["[1/2] Testing T.A/a", "[2/2] Testing T.A/b"], started = "◇ Test run started."
        #expect(Self.note(["swift", "test", "--parallel"], xctest) == nil)
        #expect(Self.note(["swift", "test", "--parallel"], xctest + [started]) != nil)
        #expect(Self.note(["swift", "test", "--parallel"], xctest + [started, TestExitGuardTests.summaries[2]]) == nil)
    }

    @Test func aFlakeIsShownUnderItsRunAndOlderRecordsStillLoad() throws {
        let old = #"{"pool":"xcode","seq":1,"endedAt":"2026-12-25T10:00:00Z","exit":0}"#
        var record = try StoreCoding.decoder().decode(RunRecord.self, from: Data(old.utf8))
        #expect(record.flakyTests == nil && RunHistory.flakyLine(record) == nil)
        record.flakyTests = ["a()", "b()"]
        record.flakyTestCount = 3
        let read = try StoreCoding.decoder().decode(RunRecord.self, from: StoreCoding.encoder().encode(record))
        #expect(read == record)
        #expect(RunHistory.table([read]).hasSuffix("\n  flaky 3: a(), b(), +1 more"))
        let hostile = #"{"pool":"xcode","seq":1,"endedAt":"2026-12-25T10:00:00Z","flakyTests":7,"flakyTestCount":"x"}"#
        #expect(try StoreCoding.decoder().decode(RunRecord.self, from: Data(hostile.utf8)).flakyTests == nil)
    }
}
