import Foundation
import Testing

/// No loop in any package's or app's tests sleeps through cancellation (#461, #480, AGENTS.md Rules "Time limits"): a
/// `try? await <clock>.sleep(…)` (or a sleep in a `do` whose `catch` neither returns, breaks nor throws; in a `for await`, `continue` ends it too) inside a
/// `while`/`for`/`repeat` body returns at once when the test's time limit cancels it, so the loop spins until its own
/// deadline, possibly forever, and a sample of a stalled run showed every pool thread doing that. Use
/// `do { try await … } catch { return/break }` (Core tests: `waitFor`, `Support/TestTiming.swift`), or end the loop on
/// `Task.isCancelled` in its header. Closures in a loop body count as in the loop.
// 3 minutes: a repo scan grows with the repo (71 s on the 3-core CI runner, #1234).
@Suite(.timeLimit(.minutes(3)), .offThePool) struct CancellableWaitGuardTests {
    static let testDirectories = SuiteTimeLimitGuardTests.testDirectories + ["apps/ios/Tests", "apps/ios/UITests"]

    typealias Token = SuiteTimeLimitGuardTests.Token

    static func tokens(of source: String) -> [Token] {
        SuiteTimeLimitGuardTests.tokens(of: LayeringGuardTests.blankingCommentsAndStrings(in: source))
    }

    static let loopKeywords: Set<Substring> = ["while", "for", "repeat"]
    /// A keyword after the loop keyword in the same header opens something else (`if`, `else`, a function).
    static let otherOpeners: Set<Substring> = ["if", "guard", "switch", "do", "catch", "else", "func", "init", "defer", "return"]
    /// A `catch` body holding one of these leaves the loop (or the helper) on cancellation.
    static let exits: Set<Substring> = ["return", "break", "throw"]

    /// Whether a `{` with this header (tokens since the previous `{`, `}` or `;` at its paren depth) opens a loop body
    /// that keeps going once cancelled (a header reading `Task.isCancelled` ends it).
    static func opensLoop(_ header: ArraySlice<Token>) -> Bool {
        var depth = 0
        var loop = false
        var checksCancellation = false
        for token in header {
            switch token.text {
            case "(", "[": depth += 1
            case ")", "]": depth -= 1
            default:
                guard depth == 0 else { continue }
                if loopKeywords.contains(token.text) {
                    loop = true
                    checksCancellation = false
                } else if otherOpeners.contains(token.text) {
                    loop = false
                } else if token.text == "isCancelled" {
                    checksCancellation = true
                }
            }
        }
        return loop && !checksCancellation
    }

    /// Whether the `{ … }` starting at `open` holds a token in `exits` (or `extra`).
    static func bodyExits(_ tokens: [Token], from open: Int, alsoExiting extra: Set<Substring> = []) -> Bool {
        var depth = 0
        for token in tokens[open...] {
            switch token.text {
            case "{": depth += 1
            case "}":
                depth -= 1
                if depth == 0 { return false }
            default:
                if exits.contains(token.text) || extra.contains(token.text) { return true }
            }
        }
        return false
    }

    /// Whether `tokens[index...]` reads `try ? await a.b.sleep (`.
    static func isSwallowedSleep(_ tokens: [Token], at index: Int) -> Bool {
        guard index + 3 < tokens.count, tokens[index].text == "try", tokens[index + 1].text == "?",
              tokens[index + 2].text == "await" else { return false }
        var k = index + 3
        while k + 1 < tokens.count {
            let text = tokens[k].text
            if text == "sleep" { return tokens[k + 1].text == "(" }
            guard text == "." || text.first.map({ $0.isLetter || $0 == "_" }) == true else { return false }
            k += 1
        }
        return false
    }

    /// Lines of each sleep in a loop that ignores cancellation, in source order.
    static func findings(in source: String) -> [Int] { findings(in: tokens(of: source)) }

    static func findings(in tokens: [Token]) -> [Int] {
        var findings: [Int] = []
        // Per open brace: in a loop, paren depth inside it, the header it interrupted, whether it holds a sleep, its header.
        struct Scope {
            var inLoop: Bool
            var parenDepth: Int
            var outerHeaderStart: Int
            var endsHeader: Bool
            var sleeps = false
            var isDo: Bool
            /// The innermost loop is a `for await`: there `continue` ends it too (the cancelled `next()` returns nil).
            var inForAwait: Bool
        }
        var scopes: [Scope] = []
        var parenDepth = 0
        var headerStart = 0
        /// The scope closed by the last `}`, while the next token may be its `catch`.
        var lastClosed: Scope?
        for (index, token) in tokens.enumerated() {
            let atScopeLevel = parenDepth == (scopes.last?.parenDepth ?? 0)
            let inLoop = scopes.last?.inLoop ?? false
            let closed = lastClosed
            lastClosed = nil
            switch token.text {
            case "(":
                parenDepth += 1
            case ")":
                parenDepth -= 1
            case "{":
                let header = tokens[headerStart..<index]
                let opensHere = atScopeLevel && Self.opensLoop(header)
                let loop = inLoop || opensHere
                let isDo = header.last?.text == "do"
                let forAwait = opensHere
                    ? zip(header, header.dropFirst()).contains { $0.text == "for" && $1.text == "await" }
                    : scopes.last?.inForAwait ?? false
                scopes.append(Scope(inLoop: loop, parenDepth: parenDepth, outerHeaderStart: headerStart, endsHeader: atScopeLevel,
                                    isDo: isDo, inForAwait: forAwait))
                headerStart = index + 1
            case "}":
                if let scope = scopes.popLast() {
                    headerStart = scope.endsHeader ? index + 1 : scope.outerHeaderStart
                    if scope.sleeps, !scopes.isEmpty { scopes[scopes.count - 1].sleeps = true }
                    lastClosed = scope
                }
            case ";":
                if atScopeLevel { headerStart = index + 1 }
            case "sleep":
                if !scopes.isEmpty { scopes[scopes.count - 1].sleeps = true }
            case "try":
                if inLoop, Self.isSwallowedSleep(tokens, at: index) { findings.append(token.line) }
            case "catch":
                // `do { …sleep… } catch { … }` that stays in the loop swallows the cancellation.
                if inLoop, let closed, closed.isDo, closed.sleeps, index + 1 < tokens.count,
                   tokens[index + 1].text == "{",
                   !Self.bodyExits(tokens, from: index + 1, alsoExiting: scopes.last?.inForAwait == true ? ["continue"] : []) {
                    findings.append(token.line)
                }
            default:
                break
            }
        }
        return findings
    }

    /// Lines of each blocking process wait: `waitUntilExit()` or a `waitpid(…)` without `WNOHANG`. Synchronous, so a
    /// time limit can't end it, and on the cooperative pool it parks a thread (#461, #469): use `TestProcess.run` or
    /// `reapChild` (Core `Tests/PercolatorCoreTests/Support`).
    static func blockingWaitFindings(in source: String) -> [Int] { blockingWaitFindings(in: tokens(of: source)) }

    static func blockingWaitFindings(in tokens: [Token]) -> [Int] {
        var findings: [Int] = []
        for (index, token) in tokens.enumerated() where index + 1 < tokens.count && tokens[index + 1].text == "(" {
            if token.text == "waitUntilExit" { findings.append(token.line) }
            if token.text == "waitpid", index == 0 || tokens[index - 1].text != "func",
               let close = SuiteTimeLimitGuardTests.closingParen(tokens, from: index + 1),
               !tokens[(index + 1)...close].contains(where: { $0.text == "WNOHANG" }) {
                findings.append(token.line)
            }
        }
        return findings
    }

    /// Calls whose closure observes cancellation: a continuation inside one is resumed (or abandoned) when the test is.
    static let cancellationScopes: Set<Substring> = ["withTaskCancellationHandler", "untilCancelled"]
    static let continuationCalls: Set<Substring> = [
        "withCheckedContinuation", "withCheckedThrowingContinuation", "withUnsafeContinuation", "withUnsafeThrowingContinuation",
    ]

    /// Every finding of the three scanners is at, or needs, one of these.
    static let reported = continuationCalls.union(["sleep", "waitUntilExit", "waitpid"])

    /// Whether `name` is a test-side wait helper: `wait` + an uppercase letter (`waitForCalls`, `waitUntilEntered`). A bare
    /// `wait()` is a gate the code under test passes, which must keep ignoring cancellation as the work it fakes does.
    static func isWaitHelper(_ name: Substring) -> Bool {
        name.hasPrefix("wait") && name.dropFirst(4).first?.isUppercase == true
    }

    /// Lines of each continuation inside a test-side wait helper (`isWaitHelper`) that isn't inside a
    /// `withTaskCancellationHandler` or `untilCancelled` closure opened on the same line (#496): a test parked in one waits
    /// forever once its time limit cancels it, and that one test keeps the whole run from ending (a full Core run sat
    /// 18 min in `ScriptedShell.waitForCaptures`).
    static func uncancellableContinuationFindings(in source: String) -> [Int] { uncancellableContinuationFindings(in: tokens(of: source)) }

    static func uncancellableContinuationFindings(in tokens: [Token]) -> [Int] {
        var findings: [Int] = []
        struct Scope {
            var inWaitHelper: Bool
            var cancellable: Bool
        }
        var scopes: [Scope] = []
        var headerStart = 0
        for (index, token) in tokens.enumerated() {
            switch token.text {
            case "{":
                // The header: this line's tokens since the last brace or `;` (an earlier statement never counts).
                var start = headerStart
                while start < index, tokens[start].line != token.line { start += 1 }
                let header = tokens[start..<index]
                let outer = scopes.last ?? Scope(inWaitHelper: false, cancellable: false)
                let opensWaitHelper = zip(header, header.dropFirst()).contains { $0.text == "func" && isWaitHelper($1.text) }
                scopes.append(Scope(
                    inWaitHelper: outer.inWaitHelper || opensWaitHelper,
                    cancellable: !opensWaitHelper && (outer.cancellable || header.contains { cancellationScopes.contains($0.text) })
                ))
                headerStart = index + 1
            case "}":
                _ = scopes.popLast()
                headerStart = index + 1
            case ";":
                headerStart = index + 1
            default:
                if continuationCalls.contains(token.text), let scope = scopes.last, scope.inWaitHelper, !scope.cancellable,
                   index == 0 || tokens[index - 1].text != "func" {
                    findings.append(token.line)
                }
            }
        }
        return findings
    }

    /// Files that may block on a process: `reapChild` (on a thread of its own), the opt-in real-host suites
    /// (`Real*Tests.swift`, env-gated, never in a default run), and the Mac UI tests' `TestDaemon` (its synchronous
    /// harness calls run from XCTest's main thread, not the cooperative pool).
    static func mayBlockOnAProcess(_ relativePath: String) -> Bool {
        relativePath.hasSuffix("/Support/ReapChild.swift")
            || (relativePath as NSString).lastPathComponent.hasPrefix("Real")
            || relativePath == "apps/mac/UITests/Support/TestDaemon.swift"
    }

    // MARK: - The repo

    @Test func noTestLoopSleepsThroughCancellation() throws {
        var files = 0
        var problems: [String] = []
        for directory in Self.testDirectories {
            let root = LayeringGuardTests.repo.appending(path: directory, directoryHint: .isDirectory)
            for file in LayeringGuardTests.swiftFiles(under: root).sorted(by: { $0.path < $1.path }) {
                files += 1
                guard let tokens = try SuiteTimeLimitGuardTests.tokens(of: file, naming: Self.reported) else { continue }
                let relative = String(file.path.dropFirst(LayeringGuardTests.repo.path.count)).trimmingPrefix("/")
                problems += Self.findings(in: tokens).map { "\(relative):\($0)" }
                if !Self.mayBlockOnAProcess(String(relative)) {
                    problems += Self.blockingWaitFindings(in: tokens).map { "\(relative):\($0): blocking process wait" }
                }
                problems += Self.uncancellableContinuationFindings(in: tokens).map { "\(relative):\($0): wait helper without a cancellation handler" }
            }
        }
        #expect(files > 200, "scanned only \(files) test files: wrong repo root?")
        #expect(problems.isEmpty, """
            A loop sleeping with `try?` (or a catch that stays in the loop) never ends when the test is cancelled: use \
            `do { try await … } catch { return/break }` (Core: `waitFor`); a fake of work that ignores cancellation: Client \
            tests' `pauseIgnoringCancellation`; a blocking process wait can't be cancelled: wait by suspending \
            (`terminationHandler`; Core: `TestProcess.run`, `reapChild`; #461, #469); a test-side `wait…` helper's continuation needs `withTaskCancellationHandler` \
            (resume it on cancel) or `untilCancelled` around it (#496):
            \(problems.joined(separator: "\n"))
            """)
    }

    // MARK: - The scanner

    @Test(arguments: [
        "while !done { try? await Task.sleep(for: .milliseconds(10)) }",
        "for _ in 0 ..< 500 where !c() { try? await Task.sleep(for: .milliseconds(10)) }",
        "repeat { try? await clock.sleep(for: .seconds(1)) } while x",
        "while x {\n    if y { try? await Task.sleep(for: .seconds(1)) }\n}",
        "for await _ in s { _ = try? await Task.sleep(for: .seconds(60)) }",
        "while x { let t = Task { try? await self.clock.sleep(until: d) } }",
        "while let v = next() { try? await Task.sleep(nanoseconds: 1) }",
        "for case let x? in xs { try? await Task.sleep(for: .seconds(1)) }",
        "outer: while true { try? await Task.sleep(for: .seconds(1)) }",
        "while x { do { try await Task.sleep(for: .seconds(1)) } catch { continue } }",
        "while x { do { try await Task.sleep(for: .seconds(1)) } catch { print(error) } }",
        "while !Task.isCancelled { for _ in 0 ..< 3 { try? await Task.sleep(for: .seconds(1)) } }",
    ])
    func aSwallowedSleepInALoopIsFlagged(source: String) {
        #expect(!Self.findings(in: source).isEmpty, Comment(rawValue: source))
    }

    @Test(arguments: [
        "func f() async { try? await Task.sleep(for: .seconds(1)) }",
        "while x { try await Task.sleep(for: .seconds(1)) }",
        "while x { do { try await Task.sleep(for: .seconds(1)) } catch { return } }",
        "while x { foo() }\ntry? await Task.sleep(for: .seconds(1))",
        "for x in xs { print(x) }\nlet t = Task { try? await Task.sleep(for: .seconds(1)) }",
        "if a { while b { c() } } else { try? await Task.sleep(for: .seconds(1)) }",
        "func f(for x: Int) async { try? await Task.sleep(for: .seconds(1)) }",
        "let a = xs.map { try? f($0) }",
        "while x { // try? await Task.sleep(for: .seconds(1))\n}",
        "while x { let s = \"try? await Task.sleep(\" }",
        "while x { try? await sleeper.sleepy() }",
        "while x, !Task.isCancelled { try? await Task.sleep(for: .seconds(1)) }",
        "for x in xs where !Task.isCancelled { try? await Task.sleep(for: .seconds(1)) }",
        "while x { do { try await Task.sleep(for: .seconds(1)) } catch { Issue.record(\"x\"); return } }",
        "while x { do { try await Task.sleep(for: .seconds(1)) } catch { throw error } }",
        "while x { do { try await Task.sleep(for: .seconds(1)) } catch { if y { f() }; break } }",
        "for await _ in s { do { try await Task.sleep(for: .seconds(60)) } catch { continue } }",
    ])
    func cancellableOrLoopFreeSleepsPass(source: String) {
        #expect(Self.findings(in: source).isEmpty, Comment(rawValue: source))
    }

    @Test func anEmptyCatchAroundASleepInALoopIsFlagged() {
        let source = """
            while !done {
                do { try await Task.sleep(for: .milliseconds(10)) } catch {}
            }
            while !done {
                do { try work() } catch {}
            }
            """
        #expect(Self.findings(in: source) == [2])
    }

    @Test func blockingProcessWaitsAreFlagged() {
        let source = """
            process.waitUntilExit()
            while waitpid(pid, &status, 0) == -1, errno == EINTR {}
            let r = waitpid(pid, &status, WNOHANG)
            // process.waitUntilExit()
            func waitpid(_ pid: Int32) {}
            let s = "waitpid(1, nil, 0)"
            """
        #expect(Self.blockingWaitFindings(in: source) == [1, 2])
    }

    @Test func aWaitHelpersContinuationOutsideACancellationScopeIsFlagged() {
        let source = """
            func waitForCalls(_ n: Int) async { await withCheckedContinuation { waiters.append($0) } }
            func waitUntilInside() async {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { waiters.append($0) }
                } onCancel: { cancelAll() }
            }
            func waitParked() async -> Int? { await untilCancelled { await withCheckedContinuation { parked = $0 } } }
            func waitUntilDone(_ task: Task<Void, Never>) async {
                _ = await untilCancelled(task)
                await withCheckedContinuation { done = $0 }
            }
            func waitForIt() async {
                await withTaskCancellationHandler(operation: { await g() }, onCancel: { await withUnsafeContinuation { _ in } })
            }
            """
        #expect(Self.uncancellableContinuationFindings(in: source) == [1, 10, 13])
    }

    /// Gates the code under test passes (`wait()`, `hold()`, `subscribe`) stand in for work that ignores cancellation
    /// and stay free to; only test-side waits are held to it.
    @Test func gatesAndCommentsAreNotFlagged() {
        let source = """
            func wait() async { await withCheckedContinuation { waiters.append($0) } }
            func subscribe() async { if held { await withCheckedContinuation { releaseWaiters.append($0) } } }
            let x = try await withCheckedThrowingContinuation { c in f(c) }
            func waiting() async { await withCheckedContinuation { w = $0 } }
            func waitForCalls() async {
                // await withCheckedContinuation { _ in }
                let s = "withUnsafeContinuation"
            }
            """
        #expect(Self.uncancellableContinuationFindings(in: source).isEmpty)
    }

    @Test(arguments: [
        ("packages/PercolatorCore/Tests/PercolatorCoreTests/Support/TestProcess.swift", false),
        ("packages/PercolatorCore/Tests/PercolatorCoreTests/Support/ReapChild.swift", true),
        ("packages/PercolatorCore/Tests/PercolatorCoreTests/Browser/RealBrowserHostTests.swift", true),
        ("packages/PercolatorCore/Tests/PercolatorCoreTests/SpawnTests.swift", false),
        ("packages/PercolatorCore/Tests/PercolatorCoreTests/Browser/BrowserHostReaperTests.swift", false),
        ("apps/mac/UITests/Support/TestDaemon.swift", true),
        ("apps/mac/UITests/InvitationUITests.swift", false),
        ("apps/mac/Tests/HostScopeTests.swift", false),
        ("packages/PercolatorSlots/Tests/SlotsTests/WorkspaceIdentityTests.swift", false),
    ])
    func onlyTheOffPoolHelpersAndOptInSuitesMayBlockOnAProcess(path: String, allowed: Bool) {
        #expect(Self.mayBlockOnAProcess(path) == allowed)
    }

    @Test func findingsCarryTheirLine() {
        let source = """
            func f() async {
                var n = 0
                while n < 3 {
                    n += 1
                    try? await Task.sleep(for: .milliseconds(1))
                }
            }
            """
        #expect(Self.findings(in: source) == [5])
    }
}
