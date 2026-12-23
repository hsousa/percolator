import Foundation
import Testing

/// No unit test waits against the wall clock (#774, AGENTS.md Rules "Wall-clock waits"): on a loaded machine the awaited
/// thing lands after the deadline and the next `#expect` fails (#756). Flagged in every package's and app's unit tests:
/// - a capped poll: a `for … in a ..< b` loop whose body sleeps and that can end early (`where`, `break`, `return`);
///   one that always runs every round is a fixed sleep (benchmark rounds), and a sleep in a `Task { }` paces that task;
/// - a deadline poll: a `while`/`repeat` loop that sleeps and compares a clock's `now` in its condition (or in a
///   `guard`/`if` of its body);
/// - a tight bound: `#expect`/`#require` of an elapsed time (`now - x`, `.duration(to:)`, or a `let` bound to one)
///   `<` a literal below `TestTiming.prompt`.
/// Wait with `waitFor { … }` (`Support/TestTiming.swift`, bounded by the test's `.timeLimit`), drive production sleeps
/// with `ManualClock`, bound "returned promptly" with `TestTiming.prompt`, and assert that something does NOT happen
/// with `staysFalse(for:)`. The UI-test targets are exempt: XCTest has no time limit to end a deadline-free wait.
// 3 minutes: a repo scan grows with the repo (71 s on the 3-core CI runner, #1234).
@Suite(.timeLimit(.minutes(3)), .offThePool) struct WallClockWaitGuardTests {
    static let testDirectories = CancellableWaitGuardTests.testDirectories.filter { !$0.hasSuffix("/UITests") }

    typealias Token = SuiteTimeLimitGuardTests.Token

    /// `TestTiming.prompt`, in seconds: a literal bound below it is a wall-clock deadline a loaded machine misses.
    static let promptSeconds = Double(TestTiming.prompt.components.seconds)

    /// The copies of `TestTiming.swift` hold the sanctioned waits (`staysFalse(for:)` has a deadline on purpose).
    static func isExempt(_ relativePath: String) -> Bool {
        (relativePath as NSString).lastPathComponent == "TestTiming.swift"
    }

    static func tokens(of source: String) -> [Token] {
        SuiteTimeLimitGuardTests.tokens(of: LayeringGuardTests.blankingCommentsAndStrings(in: source))
    }

    /// Reads of the wall clock: `ContinuousClock.now`, `clock.now`, `Date()`, `deadline.timeIntervalSinceNow`, …
    static let clockReads: Set<Substring> = [
        "now", "Date", "timeIntervalSinceNow", "CFAbsoluteTimeGetCurrent", "uptimeNanoseconds", "systemUptime",
    ]

    /// Every finding needs one of these: a poll sleeps (`usleep` too), a bound reads an elapsed time (`readsElapsed`) or a
    /// `let` holding one or a `measure`.
    static let reported: [Substring] = ["sleep", "now", "duration", "timeIntervalSince", "measure"]

    /// Whether `tokens` compare the wall clock: hold a clock read and a `<` or `>` that isn't part of `..<` or `->`.
    static func comparesNow(_ tokens: ArraySlice<Token>) -> Bool {
        guard tokens.contains(where: { clockReads.contains($0.text) }) else { return false }
        return tokens.indices.contains { index in
            let text = tokens[index].text
            guard text == "<" || text == ">" else { return false }
            if index > tokens.startIndex, tokens[index - 1].text == "." || tokens[index - 1].text == "-" { return false }
            return true
        }
    }

    /// Whether `tokens` hold a half-open or closed range operator (`..<`, `...`).
    static func holdsRange(_ tokens: ArraySlice<Token>) -> Bool {
        tokens.indices.contains { index in
            index + 2 < tokens.endIndex && tokens[index].text == "." && tokens[index + 1].text == "."
                && (tokens[index + 2].text == "<" || tokens[index + 2].text == ".")
        }
    }

    enum Loop { case cappedFor, deadline, other }

    /// What the loop keyword of `header` (the tokens before a `{`) opens, or nil when the brace isn't a loop body.
    static func loop(openedBy header: ArraySlice<Token>) -> (kind: Loop, line: Int)? {
        var depth = 0
        var keyword: Token?
        var keywordIndex = header.startIndex
        for (index, token) in zip(header.indices, header) {
            switch token.text {
            case "(", "[": depth += 1
            case ")", "]": depth -= 1
            default:
                guard depth == 0 else { continue }
                if CancellableWaitGuardTests.loopKeywords.contains(token.text) {
                    keyword = token
                    keywordIndex = index
                } else if CancellableWaitGuardTests.otherOpeners.contains(token.text) {
                    keyword = nil
                }
            }
        }
        guard let keyword else { return nil }
        let rest = header[keywordIndex...]
        switch keyword.text {
        case "for":
            // `for await x in stream` / `for try await …` ends with its sequence; an `await` in a `where` clause doesn't.
            let isAsyncSequence = rest.dropFirst().prefix(2).contains { $0.text == "await" }
            return (holdsRange(rest) && !isAsyncSequence ? .cappedFor : .other, keyword.line)
        case "while": return (comparesNow(rest) ? .deadline : .other, keyword.line)
        default: return (.other, keyword.line)
        }
    }

    /// Lines of each loop that polls against the wall clock: a capped `for` over a range, or a loop checking a clock's
    /// `now`, whose body sleeps. Closures in a loop body count as in the loop.
    static func pollFindings(in source: String) -> [Int] { pollFindings(in: tokens(of: source)) }

    static func pollFindings(in tokens: [Token]) -> [Int] {
        var findings: [Int] = []
        struct Scope {
            var loop: (kind: Loop, line: Int)?
            var isRepeat: Bool
            var parenDepth: Int
            var outerHeaderStart: Int
            var endsHeader: Bool
            /// `Task { … }`/`Task.detached { … }`: a sleep in it paces that task, not the loop around it.
            var isUnstructuredTask: Bool
            var sleeps = false
            /// Can end early: a `where` clause, or a `break`/`return` in the body. A capped poll does; a loop that always
            /// runs every round (N benchmark rounds, N spaced sends) is a fixed sleep, not a deadline.
            var endsEarly = false
        }
        var scopes: [Scope] = []
        var parenDepth = 0
        var headerStart = 0
        for (index, token) in tokens.enumerated() {
            let atScopeLevel = parenDepth == (scopes.last?.parenDepth ?? 0)
            switch token.text {
            case "(":
                parenDepth += 1
            case ")":
                parenDepth -= 1
            case "{":
                let header = tokens[headerStart..<index]
                let loop = atScopeLevel ? Self.loop(openedBy: header) : nil
                // A `guard`/`if` in a loop body that checks the clock makes the innermost loop a deadline poll. The header
                // starts at the previous brace or `;` (no newline tokens), so earlier statements may precede the keyword.
                if loop == nil, atScopeLevel, let start = header.lastIndex(where: { $0.text == "guard" || $0.text == "if" }),
                   Self.comparesNow(header[start...]), let owner = scopes.lastIndex(where: { $0.loop != nil }),
                   scopes[owner].loop?.kind == .other {
                    scopes[owner].loop?.kind = .deadline
                }
                scopes.append(Scope(loop: loop, isRepeat: header.last?.text == "repeat", parenDepth: parenDepth,
                                    outerHeaderStart: headerStart, endsHeader: atScopeLevel,
                                    isUnstructuredTask: header.last?.text == "Task" || header.suffix(3).map(\.text) == ["Task", ".", "detached"],
                                    endsEarly: loop != nil && header.contains { $0.text == "where" }))
                headerStart = index + 1
            case "}":
                guard var scope = scopes.popLast() else { break }
                headerStart = scope.endsHeader ? index + 1 : scope.outerHeaderStart
                if !scope.isUnstructuredTask, !scopes.isEmpty {
                    if scope.sleeps { scopes[scopes.count - 1].sleeps = true }
                    // A nested loop's `break` leaves that loop only; its `return` leaves this one too (close enough: both count).
                    if scope.endsEarly, scope.loop == nil { scopes[scopes.count - 1].endsEarly = true }
                }
                // `repeat { … } while now < deadline`: the condition follows the body, to the end of its line.
                if scope.isRepeat, index + 1 < tokens.count, tokens[index + 1].text == "while" {
                    var end = index + 1
                    while end < tokens.count, tokens[end].line == tokens[index + 1].line { end += 1 }
                    if Self.comparesNow(tokens[(index + 1)..<end]) { scope.loop?.kind = .deadline }
                }
                if scope.sleeps, let loop = scope.loop, loop.kind == .deadline || (loop.kind == .cappedFor && scope.endsEarly) {
                    findings.append(loop.line)
                }
            case ";":
                if atScopeLevel { headerStart = index + 1 }
            case "break", "return":
                if !scopes.isEmpty { scopes[scopes.count - 1].endsEarly = true }
            case "sleep", "usleep":
                if index + 1 < tokens.count, tokens[index + 1].text == "(", index == 0 || tokens[index - 1].text != "func",
                   !scopes.isEmpty {
                    scopes[scopes.count - 1].sleeps = true
                }
            default:
                break
            }
        }
        return findings
    }

    /// Whether `tokens` read an elapsed wall-clock time: `now - x`, `.duration(to:)`, or one of `names`.
    static func readsElapsed(_ tokens: ArraySlice<Token>, names: Set<Substring>) -> Bool {
        tokens.indices.contains { index in
            let text = tokens[index].text
            let next = index + 1 < tokens.endIndex ? tokens[index + 1].text : ""
            if text == "now", next == "-" { return true }
            if text == "duration", next == "(", index + 2 < tokens.endIndex, tokens[index + 2].text == "to" { return true }
            // A member read; `Date(timeIntervalSinceNow:)` builds an instant, it measures nothing.
            if text == "timeIntervalSince" || text == "timeIntervalSinceNow", next != ":" { return true }
            return names.contains(text) && (index == tokens.startIndex || tokens[index - 1].text != ".")
        }
    }

    /// Seconds of the `.seconds(n)`/`.milliseconds(n)` literal starting at `index` (its `.`), or nil.
    static func literalSeconds(_ tokens: [Token], at index: Int) -> Double? {
        // A bare number bounds a `TimeInterval` (`Date().timeIntervalSince(start) < 2`, `< 0.5`).
        if index < tokens.count, tokens[index].text.first?.isNumber == true {
            var number = String(tokens[index].text)
            if index + 2 < tokens.count, tokens[index + 1].text == ".", tokens[index + 2].text.first?.isNumber == true {
                number += "." + tokens[index + 2].text
            }
            return Double(number.replacingOccurrences(of: "_", with: ""))
        }
        guard index + 3 < tokens.count, tokens[index].text == ".", tokens[index + 2].text == "(" else { return nil }
        let scale: Double
        switch tokens[index + 1].text {
        case "seconds": scale = 1
        case "milliseconds": scale = 0.001
        case "microseconds": scale = 0.000_001
        default: return nil
        }
        guard let close = SuiteTimeLimitGuardTests.closingParen(tokens, from: index + 2) else { return nil }
        let number = tokens[(index + 3)..<close].map(\.text).joined().replacingOccurrences(of: "_", with: "")
        return Double(number).map { $0 * scale }
    }

    /// Lines of each `#expect`/`#require` bounding an elapsed wall-clock time below `promptSeconds`.
    static func boundFindings(in source: String) -> [Int] { boundFindings(in: tokens(of: source)) }

    static func boundFindings(in tokens: [Token]) -> [Int] {
        // `let elapsed = ContinuousClock.now - start` (or `….duration(to: …)`, `clock.measure { … }`): the rest of the line decides.
        var names: Set<Substring> = []
        for index in tokens.indices where tokens[index].text == "let" && index + 2 < tokens.count && tokens[index + 2].text == "=" {
            var end = index + 3
            while end < tokens.count, tokens[end].line == tokens[index].line { end += 1 }
            let value = tokens[(index + 3)..<end]
            if readsElapsed(value, names: []) || value.contains(where: { $0.text == "measure" }) { names.insert(tokens[index + 1].text) }
        }
        var findings: [Int] = []
        for index in tokens.indices where tokens[index].text == "#expect" || tokens[index].text == "#require" {
            guard index + 1 < tokens.count, tokens[index + 1].text == "(",
                  let close = SuiteTimeLimitGuardTests.closingParen(tokens, from: index + 1) else { continue }
            for k in (index + 2)..<close where tokens[k].text == "<" && tokens[k - 1].text != "." {
                let bound = tokens[k + 1].text == "=" ? k + 2 : k + 1
                // `abs(a.timeIntervalSince(b)) < 0.01` compares two instants (a round-trip tolerance), it times nothing.
                let left = tokens[(index + 2)..<k]
                guard let seconds = literalSeconds(tokens, at: bound), seconds < promptSeconds,
                      !left.contains(where: { $0.text == "abs" }), readsElapsed(left, names: names) else { continue }
                findings.append(tokens[index].line)
                break
            }
        }
        return findings
    }

    // MARK: - The repo

    @Test func noUnitTestWaitsAgainstTheWallClock() throws {
        var files = 0
        var problems: [String] = []
        for directory in Self.testDirectories {
            let root = LayeringGuardTests.repo.appending(path: directory, directoryHint: .isDirectory)
            for file in LayeringGuardTests.swiftFiles(under: root).sorted(by: { $0.path < $1.path }) {
                files += 1
                let relative = String(String(file.path.dropFirst(LayeringGuardTests.repo.path.count)).trimmingPrefix("/"))
                guard !Self.isExempt(relative) else { continue }
                guard let tokens = try SuiteTimeLimitGuardTests.tokens(of: file, naming: Self.reported) else { continue }
                problems += Self.pollFindings(in: tokens).map { "\(relative):\($0): poll with a wall-clock cap" }
                problems += Self.boundFindings(in: tokens).map { "\(relative):\($0): elapsed bound below TestTiming.prompt" }
            }
        }
        #expect(files > 200, "scanned only \(files) test files: wrong repo root?")
        #expect(problems.isEmpty, """
            A wall-clock deadline fails on a loaded machine (#774): poll with `waitFor { … }` (`Support/TestTiming.swift`; \
            the test's `.timeLimit` bounds it), drive a production sleep with an injected `ManualClock`, bound "returned \
            promptly" with `TestTiming.prompt`, assert that something does NOT happen with `staysFalse(for:)`:
            \(problems.joined(separator: "\n"))
            """)
    }

    /// The UI-test targets stay out: XCTest has no `.timeLimit`, so a deadline-free wait would hang to the xcslot watchdog.
    @Test func scansEveryUnitTestRootAndNoUITestTarget() {
        #expect(Self.testDirectories.contains("apps/mac/Tests"))
        #expect(Self.testDirectories.contains("apps/ios/Tests"))
        #expect(Self.testDirectories.contains("packages/PercolatorCore/Tests"))
        #expect(!Self.testDirectories.contains { $0.hasSuffix("UITests") })
        #expect(Self.isExempt("packages/PercolatorCore/Tests/PercolatorCoreTests/Support/TestTiming.swift"))
        #expect(!Self.isExempt("packages/PercolatorCore/Tests/PercolatorCoreTests/Support/TestTimingTests.swift"))
    }

    // MARK: - The scanner

    @Test(arguments: [
        "for _ in 0 ..< 500 where !done { try await Task.sleep(for: .milliseconds(10)) }",
        "for _ in 0..<100 {\n    if c() { return true }\n    try await Task.sleep(for: .milliseconds(20))\n}",
        "for _ in 0 ..< 500 where !c() { do { try await Task.sleep(for: .milliseconds(10)) } catch { break } }",
        "for attempt in 1...40 {\n    if ready() { break }\n    try await clock.sleep(for: .seconds(1))\n}",
        "for _ in 0 ..< tries where !done { Thread.sleep(forTimeInterval: 0.01) }",
        "for _ in 0 ..< 50 {\n    guard !done else { return }\n    usleep(1000)\n}",
        "while await r.ended.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }",
        "while ContinuousClock.now < deadline {\n    if c() { return true }\n    do { try await Task.sleep(for: .milliseconds(5)) } catch { break }\n}",
        "while !c(), clock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }",
        "while Date.now < deadline { Thread.sleep(forTimeInterval: 0.002) }",
        "while deadline > .now { try await Task.sleep(for: .milliseconds(1)) }",
        "while true {\n    guard ContinuousClock.now < deadline, !Task.isCancelled else { return }\n    try await Task.sleep(for: .milliseconds(5))\n}",
        "while !done {\n    if ContinuousClock.now > deadline { break }\n    try await Task.sleep(for: .milliseconds(5))\n}",
        "repeat {\n    try await Task.sleep(for: .milliseconds(5))\n} while ContinuousClock.now < deadline",
        "while deadline.map({ ContinuousClock.now < $0 }) ?? true { try await Task.sleep(for: .milliseconds(10)) }",
        "while Date() < deadline {\n    if c() { return true }\n    do { try await Task.sleep(for: .milliseconds(20)) } catch { break }\n}",
        "while deadline.timeIntervalSinceNow > 0 { try await Task.sleep(for: .milliseconds(20)) }",
        "while Date().timeIntervalSince(start) < 5 { usleep(1000) }",
        "while !done {\n    attempts += 1\n    if ContinuousClock.now > deadline { break }\n    try await Task.sleep(for: .milliseconds(5))\n}",
        "while !done {\n    if ready() { work() } else if clock.now - began > limit { break }\n    try await Task.sleep(for: .milliseconds(5))\n}",
        "while !done {\n    let left = total - used\n    guard clock.now < deadline else { return }\n    usleep(1000)\n}",
        "for _ in 0 ..< 100 where await !probe.done { try await Task.sleep(for: .milliseconds(10)) }",
    ])
    func aPollWithAWallClockCapIsFlagged(source: String) {
        #expect(!Self.pollFindings(in: source).isEmpty, Comment(rawValue: source))
    }

    @Test(arguments: [
        "while true {\n    if try await condition() { return true }\n    do { try await Task.sleep(for: .milliseconds(10)) } catch { return false }\n}",
        "while !done { try await Task.sleep(for: .milliseconds(10)) }",
        "for _ in 0 ..< 50 { await Task.yield() }",
        "for _ in 0 ..< 3 { gate.release() }\ntry await Task.sleep(for: .seconds(1))",
        "for x in xs { try await Task.sleep(for: .milliseconds(1)) }",
        "for await _ in stream { try await Task.sleep(for: .milliseconds(1)) }",
        "for try await _ in lines(0 ..< 3) where keep { try await Task.sleep(for: .milliseconds(1)) }",
        "while !done {\n    let now = clock.now\n    if rounds < 3 { rounds += 1 }\n    try await Task.sleep(for: .milliseconds(1))\n}",
        "while ContinuousClock.now < deadline { spin() }",
        "while clock.now < deadline { await Task.yield() }",
        "for _ in 0 ..< 3 { // try await Task.sleep(for: .seconds(1))\n}",
        "for _ in 0 ..< 3 { let s = \"Task.sleep(\" }",
        "for _ in 0 ..< 3 { clock.advance(by: .seconds(1)); await clock.waitForSleepers(1) }",
        "if ContinuousClock.now < deadline { try await Task.sleep(for: .seconds(1)) }",
        "func f() async throws { for _ in 0 ..< 3 { g() } }\nfunc sleep(_ n: Int) {}",
        "while x { let now = clock.now; total += now - last; try await Task.sleep(for: .milliseconds(1)) }",
        "for round in 0..<200 {\n    let fire = Task.detached {\n        do { try await Task.sleep(for: .microseconds(100)) } catch { return }\n        latch.fire()\n    }\n    await fire.value\n}",
        "for _ in 0 ..< 3 { tasks.append(Task { try await Task.sleep(for: .seconds(60)) }) }",
        "for _ in 0..<runs {\n    first.append(try await time())\n    try await Task.sleep(for: away)\n    second.append(try await time())\n}",
        "for _ in 0 ..< 3 { send(); usleep(1000) }",
    ])
    func aWaitWithoutAWallClockCapPasses(source: String) {
        #expect(Self.pollFindings(in: source).isEmpty, Comment(rawValue: source))
    }

    @Test func pollFindingsNameTheLoopsLine() {
        let source = """
            func eventually(_ condition: () -> Bool) async -> Bool {
                let deadline = ContinuousClock.now + .seconds(5)
                while ContinuousClock.now < deadline {
                    if condition() { return true }
                    do { try await Task.sleep(for: .milliseconds(10)) } catch { break }
                }
                return condition()
            }
            for _ in 0 ..< 3 { work() }
            for _ in 0 ..< 500 where !done {
                try await Task.sleep(for: .milliseconds(10))
            }
            """
        #expect(Self.pollFindings(in: source) == [3, 10])
    }

    @Test(arguments: [
        "#expect(ContinuousClock.now - start < .seconds(1))",
        "#expect(ContinuousClock.now - started < .seconds(1.5))",
        "#expect(ContinuousClock.now - started <= .milliseconds(500), \"prompt\")",
        "#expect(start.duration(to: .now) < .seconds(2))",
        "#expect(started.duration(to: clock.now) < .seconds(14))",
        "let elapsed = ContinuousClock.now - start\n#expect(elapsed < .milliseconds(500))",
        "let took = start.duration(to: .now)\n#expect(took < .seconds(10), \"\\(took)\")",
        "let elapsed = ContinuousClock().measure { work() }\n#expect(elapsed < .seconds(8))",
        "let elapsed = try await clock.measure {\n    try await work()\n}\n#expect(elapsed < .seconds(2))",
        "try #require(ContinuousClock.now - start < .seconds(5))",
        "#expect(ContinuousClock.now - start < .seconds(14.999))",
        "#expect(Date().timeIntervalSince(start) < 2)",
        "let elapsed = Date().timeIntervalSince(start)\n#expect(elapsed < 0.5)",
        "#expect(-start.timeIntervalSinceNow < 1.5)",
    ])
    func anElapsedBoundBelowPromptIsFlagged(source: String) {
        #expect(!Self.boundFindings(in: source).isEmpty, Comment(rawValue: source))
    }

    @Test(arguments: [
        "#expect(ContinuousClock.now - start < TestTiming.prompt)",
        "#expect(ContinuousClock.now - start < .seconds(15))",
        "#expect(ContinuousClock.now - start < .seconds(28), \"not the 30 s timeout\")",
        "#expect(ContinuousClock.now - start >= .seconds(1))",
        "#expect(ContinuousClock.now - start > .milliseconds(50))",
        "let elapsed = ContinuousClock.now - start\n#expect(elapsed < TestTiming.prompt)",
        "let elapsed = ContinuousClock.now - start\n#expect(elapsed >= .milliseconds(100))",
        "#expect(delays.count < 3)",
        "#expect(Date().timeIntervalSince(start) < 20)",
        "#expect(a.timeIntervalSince(b) > 1)",
        "#expect(abs(activity.timeIntervalSince(stamp)) < 0.01)",
        "let stamp = Date(timeIntervalSinceNow: -100).rounded()\n#expect(abs(stamp.distance(to: other)) < 0.01)",
        "#expect(backoff.delay < .seconds(1))",
        "#expect(model.elapsed < .seconds(1))",
        "// #expect(ContinuousClock.now - start < .seconds(1))",
        "let elapsed = ContinuousClock.now - start\nprint(elapsed < .seconds(1))",
    ])
    func aLooseOrUnrelatedBoundPasses(source: String) {
        #expect(Self.boundFindings(in: source).isEmpty, Comment(rawValue: source))
    }
}
