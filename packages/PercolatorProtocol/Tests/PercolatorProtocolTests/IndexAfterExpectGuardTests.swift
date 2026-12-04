import Foundation
import Testing

/// No test subscripts an array that only an `#expect` measured (#618): `#expect(xs.count == 2)` then `xs[1]` traps when
/// `xs` is short, and a trap kills the whole test process (every other test's result with it) instead of failing one
/// test. Under a time limit that is the normal case: a cancelled wait returns what it has. Check with
/// `try #require(xs.count == 2)` (or a `guard … else { return }`) before indexing. A lint for the common shape, not a
/// proof: it reads only `xs.count ==|>=|> <literal>` checks and literal subscripts outside strings, and any `#require` or
/// `guard` naming `xs.count` clears `xs`.
// 3 minutes: a repo scan grows with the repo (71 s on the 3-core CI runner, #1234).
@Suite(.timeLimit(.minutes(3)), .offThePool) struct IndexAfterExpectGuardTests {
    typealias Token = SuiteTimeLimitGuardTests.Token

    static func isIdentifier(_ text: Substring) -> Bool {
        text.first.map { $0.isLetter || $0 == "_" } == true
    }

    static func isIntegerLiteral(_ text: Substring) -> Bool {
        !text.isEmpty && text.allSatisfy(\.isNumber)
    }

    /// The `a.b.c` chain ending at `end` (inclusive), joined; nil unless `end` is an identifier.
    static func chain(_ tokens: [Token], endingAt end: Int) -> (start: Int, text: String)? {
        guard end >= 0, isIdentifier(tokens[end].text), tokens[end].text != "await", tokens[end].text != "try" else { return nil }
        var start = end
        while start >= 2, tokens[start - 1].text == ".", isIdentifier(tokens[start - 2].text) { start -= 2 }
        return (start, tokens[start...end].map(\.text).joined())
    }

    /// Chains `x` measured as `x.count == N`, `x.count >= N` or `x.count > N` (N a literal) in `tokens[range]`.
    static func countChecks(_ tokens: [Token], in range: Range<Int>) -> [String] {
        var chains: [String] = []
        for index in range where tokens[index].text == "count" && index >= 2 && tokens[index - 1].text == "." {
            var k = index + 1
            guard k < range.upperBound else { continue }
            switch tokens[k].text {
            case "=":
                guard k + 1 < range.upperBound, tokens[k + 1].text == "=" else { continue }
                k += 2
            case ">":
                k += 1
                if k < range.upperBound, tokens[k].text == "=" { k += 1 }
            default:
                continue
            }
            guard k < range.upperBound, isIntegerLiteral(tokens[k].text),
                  let measured = chain(tokens, endingAt: index - 2) else { continue }
            chains.append(measured.text)
        }
        return chains
    }

    /// Chains whose `.count` `tokens[range]` mentions at all (a `#require` or `guard` on it makes indexing safe).
    static func mentionedCounts(_ tokens: [Token], in range: Range<Int>) -> Set<String> {
        var chains: Set<String> = []
        for index in range where tokens[index].text == "count" && index >= 2 && tokens[index - 1].text == "." {
            if let measured = chain(tokens, endingAt: index - 2) { chains.insert(measured.text) }
        }
        return chains
    }

    /// Lines of each `x[<literal>]` after an `#expect` measured `x.count`, in the same scope, with no `#require` or
    /// `guard` on `x.count` between.
    static func findings(in source: String) -> [Int] {
        let tokens = SuiteTimeLimitGuardTests.tokens(of: LayeringGuardTests.blankingCommentsAndStrings(in: source))
        var findings: [Int] = []
        /// Chain → the brace depth its `#expect` was in.
        var tracked: [String: Int] = [:]
        var depth = 0
        /// Chains an `#expect` measures, up to its closing paren: a subscript there is short-circuited by the check
        /// (`xs.count == 2 && xs[1] …`).
        var shield: (chains: [String], end: Int) = ([], -1)
        for (index, token) in tokens.enumerated() {
            switch token.text {
            case "{":
                depth += 1
            case "}":
                depth -= 1
                tracked = tracked.filter { $0.value <= depth }
            case "#expect", "#require":
                guard index + 1 < tokens.count, tokens[index + 1].text == "(",
                      let close = SuiteTimeLimitGuardTests.closingParen(tokens, from: index + 1) else { break }
                if token.text == "#expect" {
                    let checks = countChecks(tokens, in: (index + 2)..<close)
                    for measured in checks { tracked[measured] = depth }
                    if !checks.isEmpty { shield = (checks, close) }
                } else {
                    for measured in mentionedCounts(tokens, in: (index + 2)..<close) { tracked[measured] = nil }
                }
            case "guard":
                var end = index + 1
                while end < tokens.count, tokens[end].text != "else" { end += 1 }
                for measured in mentionedCounts(tokens, in: (index + 1)..<end) { tracked[measured] = nil }
            case "[":
                guard !tracked.isEmpty, index + 2 < tokens.count, isIntegerLiteral(tokens[index + 1].text),
                      tokens[index + 2].text == "]", let subscripted = chain(tokens, endingAt: index - 1),
                      subscripted.start == 0 || tokens[subscripted.start - 1].text != ".",
                      tracked[subscripted.text] != nil,
                      index > shield.end || !shield.chains.contains(subscripted.text) else { break }
                findings.append(token.line)
            default:
                break
            }
        }
        return findings
    }

    // MARK: - The repo

    @Test func noTestIndexesWhatOnlyAnExpectMeasured() throws {
        var files = 0
        var problems: [String] = []
        for directory in CancellableWaitGuardTests.testDirectories {
            let root = LayeringGuardTests.repo.appending(path: directory, directoryHint: .isDirectory)
            for file in LayeringGuardTests.swiftFiles(under: root).sorted(by: { $0.path < $1.path }) {
                files += 1
                let source = try String(contentsOf: file, encoding: .utf8)
                let relative = String(file.path.dropFirst(LayeringGuardTests.repo.path.count)).trimmingPrefix("/")
                problems += Self.findings(in: source).map { "\(relative):\($0)" }
            }
        }
        #expect(files > 200, "scanned only \(files) test files: wrong repo root?")
        #expect(problems.isEmpty, """
            Indexing after `#expect(xs.count == N)` traps when the check failed (a cancelled wait leaves xs short) and the \
            trap kills the whole test run: use `try #require(xs.count == N)` before the subscript (#618):
            \(problems.joined(separator: "\n"))
            """)
    }

    // MARK: - The scanner

    @Test(arguments: [
        "#expect(xs.count == 2)\n#expect(xs[1] == y)",
        "#expect(f.calls.count >= 1)\nlet c = f.calls[0]",
        "#expect(await a.b.count > 0)\nlet c = a.b[0]",
        "#expect(xs.count == 2, \"why\")\nguard case .x = xs[1] else { return }",
        "#expect(xs.count == 1)\nif ok { #expect(xs[0] == 1) }",
        "#expect(parts.count == 2 && parts[1] == p)\nlet i = Int(parts[0])",
    ])
    func indexingAfterAnExpectIsFlagged(source: String) {
        #expect(!Self.findings(in: source).isEmpty, Comment(rawValue: source))
    }

    @Test(arguments: [
        "try #require(xs.count == 2)\n#expect(xs[1] == y)",
        "#expect(xs.count == 2)\ntry #require(xs.count == 2)\n#expect(xs[1] == y)",
        "#expect(xs.count == 2)\nguard xs.count == 2 else { return }\nlet a = xs[1]",
        "#expect(xs.count == 2 && xs[1] == y)",
        "#expect(xs.count == 2)\n#expect(ys[1] == y)",
        "#expect(xs.count == 2)\n#expect(a.xs[1] == y)",
        "#expect(xs.count == n)\n#expect(xs[1] == y)",
        "#expect(xs.count < 3)\n#expect(xs[1] == y)",
        "func f() { #expect(xs.count == 2) }\nlet a = xs[1]",
        "#expect(xs.count == 2)\nlet a = xs[i]",
        "#expect(xs.count == 2) // xs[1]\nlet s = \"xs[1]\"",
        "#expect(xs.count == 2)\ntry #require(await poll { xs.count == 3 })\n#expect(xs[2] == y)",
    ])
    func guardedOrUnrelatedIndexingPasses(source: String) {
        #expect(Self.findings(in: source).isEmpty, Comment(rawValue: source))
    }

    @Test func findingsCarryTheirLine() {
        let source = """
            func f() async throws {
                let xs = await collect()
                #expect(xs.count == 2)
                #expect(xs[0] == 1)
                #expect(xs[1] == 2)
            }
            """
        #expect(Self.findings(in: source) == [4, 5])
    }
}
