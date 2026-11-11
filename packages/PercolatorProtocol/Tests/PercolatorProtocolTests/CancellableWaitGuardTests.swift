import Foundation
import Testing

/// No loop in PercolatorCore's tests sleeps through cancellation (#461, AGENTS.md Rules "Time limits"): a
/// `try? await <clock>.sleep(…)` (or a sleep in a `do` whose `catch {}` is empty) inside a `while`/`for`/`repeat` body
/// returns at once when the test's time limit cancels it, so the loop spins until its own deadline, possibly forever, and
/// a sample of a stalled run showed every pool thread doing that. Use `waitFor` (Core `Support/TestTiming.swift`) or
/// `do { try await … } catch { return/break }`. Closures in a loop body count as in the loop.
@Suite(.timeLimit(.minutes(1))) struct CancellableWaitGuardTests {
    static let testDirectories = ["packages/PercolatorCore/Tests"]

    typealias Token = SuiteTimeLimitGuardTests.Token

    static let loopKeywords: Set<Substring> = ["while", "for", "repeat"]
    /// A keyword after the loop keyword in the same header opens something else (`if`, `else`, a function).
    static let otherOpeners: Set<Substring> = ["if", "guard", "switch", "do", "catch", "else", "func", "init", "defer", "return"]

    /// Whether a `{` with this header (tokens since the previous `{`, `}` or `;` at its paren depth) opens a loop body.
    static func opensLoop(_ header: ArraySlice<Token>) -> Bool {
        var depth = 0
        var loop = false
        for token in header {
            switch token.text {
            case "(", "[": depth += 1
            case ")", "]": depth -= 1
            default:
                guard depth == 0 else { continue }
                if loopKeywords.contains(token.text) { loop = true } else if otherOpeners.contains(token.text) { loop = false }
            }
        }
        return loop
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
    static func findings(in source: String) -> [Int] {
        let tokens = SuiteTimeLimitGuardTests.tokens(of: LayeringGuardTests.blankingCommentsAndStrings(in: source))
        var findings: [Int] = []
        // Per open brace: in a loop, paren depth inside it, the header it interrupted, whether it holds a sleep, its header.
        struct Scope {
            var inLoop: Bool
            var parenDepth: Int
            var outerHeaderStart: Int
            var endsHeader: Bool
            var sleeps = false
            var isDo: Bool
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
                let loop = inLoop || (atScopeLevel && Self.opensLoop(header))
                let isDo = header.last?.text == "do"
                scopes.append(Scope(inLoop: loop, parenDepth: parenDepth, outerHeaderStart: headerStart, endsHeader: atScopeLevel, isDo: isDo))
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
                // `do { …sleep… } catch {}`: the empty catch swallows the cancellation.
                if inLoop, let closed, closed.isDo, closed.sleeps, index + 2 < tokens.count,
                   tokens[index + 1].text == "{", tokens[index + 2].text == "}" {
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
    static func blockingWaitFindings(in source: String) -> [Int] {
        let tokens = SuiteTimeLimitGuardTests.tokens(of: LayeringGuardTests.blankingCommentsAndStrings(in: source))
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

    /// Files that may block on a process: `reapChild` (on a thread of its own), and the opt-in real-host
    /// suites (`Real*Tests.swift`, env-gated, never in a default run).
    static func mayBlockOnAProcess(_ relativePath: String) -> Bool {
        relativePath.hasSuffix("/Support/ReapChild.swift")
            || (relativePath as NSString).lastPathComponent.hasPrefix("Real")
    }

    // MARK: - The repo

    @Test func noLoopInCoreTestsSleepsThroughCancellation() throws {
        var files = 0
        var problems: [String] = []
        for directory in Self.testDirectories {
            let root = LayeringGuardTests.repo.appending(path: directory, directoryHint: .isDirectory)
            for file in LayeringGuardTests.swiftFiles(under: root).sorted(by: { $0.path < $1.path }) {
                files += 1
                let source = try String(contentsOf: file, encoding: .utf8)
                let relative = String(file.path.dropFirst(LayeringGuardTests.repo.path.count)).trimmingPrefix("/")
                problems += Self.findings(in: source).map { "\(relative):\($0)" }
                if !Self.mayBlockOnAProcess(String(relative)) {
                    problems += Self.blockingWaitFindings(in: source).map { "\(relative):\($0): blocking process wait" }
                }
            }
        }
        #expect(files > 200, "scanned only \(files) test files: wrong repo root?")
        #expect(problems.isEmpty, """
            A loop sleeping with `try?` (or an empty catch) never ends when the test is cancelled: use `waitFor` or \
            `do { try await … } catch { return }`; a blocking process wait can't be cancelled: use `TestProcess.run` or \
            `reapChild` (#461, #469):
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

    @Test(arguments: [
        ("packages/PercolatorCore/Tests/PercolatorCoreTests/Support/TestProcess.swift", false),
        ("packages/PercolatorCore/Tests/PercolatorCoreTests/Support/ReapChild.swift", true),
        ("packages/PercolatorCore/Tests/PercolatorCoreTests/Browser/RealBrowserHostTests.swift", true),
        ("packages/PercolatorCore/Tests/PercolatorCoreTests/SpawnTests.swift", false),
        ("packages/PercolatorCore/Tests/PercolatorCoreTests/Browser/BrowserHostReaperTests.swift", false),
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
