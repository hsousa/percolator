import Foundation

/// Why a failed test run can't be judged, for the note that it isn't run again.
public struct TestEvidenceError: Error, Equatable, Sendable {
    public var reason: String
    /// A test target started and never ended: with exit 0 a wrong pass, not only missing evidence.
    public var unfinished: Bool

    public init(reason: String, unfinished: Bool = false) {
        self.reason = reason
        self.unfinished = unfinished
    }
}

/// What a run says about its tests, from the tool's own records, never from its exit code (#1602).
public struct TestEvidence: Equatable, Sendable {
    /// Every failed test's id, sorted: `<target>.<suite…>/<test>/<file:line:column>` (`swift test`),
    /// `<target>/<suite…>/<test>` (`xcodebuild`).
    public var failed: [String] = []
    /// What to select to run the failed tests' suites again (the test itself outside a suite), sorted.
    public var suites: [String] = []
    /// The tests that ran to their end (`swift test`) or passed (`xcodebuild`).
    var ran: Set<String> = []
    /// How many tests (suites don't count) ran to their end.
    public var testCount = 0

    /// Whether this second run shows every test in `first` failed passing.
    public func proves(_ first: TestEvidence) -> Bool { failed.isEmpty && !first.failed.isEmpty && ran.isSuperset(of: first.failed) }

    /// `failed` for people: without the source location `swift test`'s ids end with.
    public var failedNames: [String] {
        failed.map { $0.replacing(#/\/[^\/]+:[0-9]+:[0-9]+$/#, with: "") }
    }
}

// MARK: swift test

extension TestEvidence {
    private struct Line: Decodable {
        struct Payload: Decodable {
            struct Issue: Decodable {
                var isFailure: Bool?
                var isKnown: Bool?
            }
            var kind: String
            var id: String?
            var name: String?
            var testID: String?
            var issue: Issue?
        }
        var kind: String
        var payload: Payload
    }

    /// `swift test --event-stream-output-path`: one `runStarted`/`runEnded` pair per test target. Throws when a target
    /// didn't finish (a crash hides the tests after it), the stream is cut off, or an issue belongs to no test.
    public static func swiftEvents(_ data: Data) throws(TestEvidenceError) -> TestEvidence {
        let decoder = JSONDecoder()
        var tests: [String: Line.Payload] = [:]
        var failed: Set<String> = []
        var stopped: Set<String> = []
        var evidence = TestEvidence()
        var started = 0, ended = 0
        // The first one; thrown only once all targets are counted, since `unfinished` matters more.
        var problem: String?
        for bytes in data.split(separator: 0x0A) {
            guard let line = try? decoder.decode(Line.self, from: bytes) else {
                problem = problem ?? "its event stream is cut off"
                continue
            }
            let payload = line.payload
            if line.kind == "test", let id = payload.id { tests[id] = payload }
            guard line.kind == "event" else { continue }
            switch payload.kind {
            case "runStarted": started += 1
            case "runEnded": ended += 1
            case "testEnded": if let id = payload.testID { evidence.ran.insert(id) }
            // Followed by `testEnded` all the same.
            case "testCancelled", "testCaseCancelled", "testSkipped": if let id = payload.testID { stopped.insert(id) }
            case "issueRecorded" where payload.issue.map({ $0.isFailure ?? !($0.isKnown ?? false) }) ?? true:
                if let id = payload.testID { failed.insert(id) } else { problem = problem ?? "an issue belongs to no test" }
            default: break
            }
        }
        guard started > 0, started == ended else {
            throw TestEvidenceError(
                reason: "a test target did not finish (a crash or a build error hides tests that never ran)", unfinished: started > ended
            )
        }
        if let problem { throw TestEvidenceError(reason: problem) }
        evidence.ran.subtract(stopped)
        evidence.testCount = evidence.ran.count { tests[$0]?.kind == "function" }
        evidence.failed = failed.sorted()
        var suites: Set<String> = []
        for id in evidence.failed {
            guard let test = tests[id] else { throw TestEvidenceError(reason: "a failed test is not listed") }
            suites.insert("^" + quoted(suite(id: id, test: test)))
        }
        evidence.suites = suites.sorted()
        return evidence
    }

    /// The id prefix of the test's suite, of the test itself outside one.
    private static func suite(id: String, test: Line.Payload) -> String {
        if test.kind == "suite" { return id + "/" }
        let path = id.lastIndex(of: "/").map { String(id[..<$0]) } ?? id
        guard let name = test.name, path.hasSuffix("/" + name) else { return path + "/" }
        return String(path.dropLast(name.count))
    }

    /// For `--filter`, a regular expression.
    private static func quoted(_ text: String) -> String {
        text.reduce(into: "") { result, character in
            if #"\^$.|?*+()[]{}/"#.contains(character) { result.append("\\") }
            result.append(character)
        }
    }

    /// The first of `TestOutputFacts.failedTargets` that none of the failed tests explains: one that never started leaves no
    /// event, and XCTest never does.
    public func unexplained(_ targets: [String]) -> String? {
        targets.first { target in
            let library = " (Swift Testing)"
            return !target.hasSuffix(library) || !failed.contains { $0.hasPrefix(target.dropLast(library.count) + ".") }
        }
    }
}

// MARK: xcodebuild

/// `xcrun xcresulttool get test-results summary`.
public struct TestBundleSummary: Decodable, Sendable {
    public struct Failure: Decodable, Sendable {
        var failureText: String?
        var targetName: String
        var testIdentifierString: String
    }

    public var result: String
    public var totalTestCount: Int
    public var failedTests: Int
    public var skippedTests: Int?
    public var testFailures: [Failure]?

    /// Whether the whole run passed.
    public var passed: Bool { result == "Passed" && failedTests == 0 }
    /// How many tests ran: a skipped one didn't.
    public var testCount: Int { max(0, totalTestCount - (skippedTests ?? 0)) }

    /// The failed run's evidence. Throws on a crash (every test running then counts as failed, later ones never ran) and
    /// when a failure isn't listed.
    public func failures() throws(TestEvidenceError) -> TestEvidence {
        let failures = testFailures ?? []
        if failures.contains(where: { $0.failureText?.hasPrefix("Crash:") == true }) { throw TestEvidenceError(reason: "a test crashed") }
        let failed = Set(failures.map { "\($0.targetName)/\($0.testIdentifierString)" })
        guard !failed.isEmpty, failed.count == failedTests else { throw TestEvidenceError(reason: "its result bundle does not list every failure") }
        let suites = Set(failed.map { id in
            let parts = id.split(separator: "/")
            return parts.count > 2 ? parts.dropLast().joined(separator: "/") : id
        })
        var evidence = TestEvidence(failed: failed.sorted(), suites: suites.sorted())
        evidence.testCount = testCount
        return evidence
    }
}

/// `xcrun xcresulttool get test-results tests`.
public struct TestBundleTests: Decodable, Sendable {
    struct Node: Decodable, Sendable {
        var nodeType: String?
        var name: String?
        var nodeIdentifier: String?
        var result: String?
        var children: [Node]?
    }

    var testNodes: [Node]

    /// The second run's evidence: the tests that passed (or failed as expected) everywhere they ran; nil unless the run passed.
    public func evidence(_ summary: TestBundleSummary) -> TestEvidence? {
        guard summary.passed, summary.totalTestCount > 0 else { return nil }
        var passed: Set<String> = [], other: Set<String> = []
        func visit(_ node: Node, target: String) {
            let target = node.nodeType?.hasSuffix("test bundle") == true ? node.name ?? target : target
            if node.nodeType == "Test Case", let test = node.nodeIdentifier {
                let id = "\(target)/\(test)"
                if node.result == "Passed" || node.result == "Expected Failure" { passed.insert(id) } else { other.insert(id) }
            }
            for child in node.children ?? [] { visit(child, target: target) }
        }
        for node in testNodes { visit(node, target: "") }
        return TestEvidence(ran: passed.subtracting(other))
    }
}
