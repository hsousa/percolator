import Foundation
import Testing

/// No test orders a window in itself (#883): only each target's `Support/TestWindow.swift` may, and it keeps the
/// window off every screen. A test window ordered in at its default origin shows in the corner of the person's
/// desktop on every run, in every worktree.
// 3 minutes: a repo scan grows with the repo (71 s on the 3-core CI runner, #1234).
@Suite(.timeLimit(.minutes(3)), .offThePool) struct TestWindowGuardTests {
    static let orderingCalls: Set<Substring> = [
        "orderFront", "orderFrontRegardless", "makeKeyAndOrderFront", "orderBack", "orderWindow", "setIsVisible",
    ]
    static let allowed: Set<String> = [
        "apps/mac/Tests/Support/TestWindow.swift",
        "packages/PercolatorUI/Tests/PercolatorUITests/Support/TestWindow.swift",
    ]

    /// Lines calling one of `orderingCalls` outside comments and strings.
    static func findings(in source: String) -> [Int] {
        let tokens = SuiteTimeLimitGuardTests.tokens(of: LayeringGuardTests.blankingCommentsAndStrings(in: source))
        return tokens.indices.compactMap { index in
            guard orderingCalls.contains(tokens[index].text), index + 1 < tokens.count, tokens[index + 1].text == "(" else { return nil }
            return tokens[index].line
        }
    }

    // MARK: - The repo

    @Test func noTestOrdersAWindowOnScreen() throws {
        var files = 0
        var sawAllowed: Set<String> = []
        var problems: [String] = []
        for directory in SuiteTimeLimitGuardTests.testDirectories {
            let root = LayeringGuardTests.repo.appending(path: directory, directoryHint: .isDirectory)
            for file in LayeringGuardTests.swiftFiles(under: root).sorted(by: { $0.path < $1.path }) {
                files += 1
                let relative = String(file.path.dropFirst(LayeringGuardTests.repo.path.count).trimmingPrefix("/"))
                if Self.allowed.contains(relative) {
                    sawAllowed.insert(relative)
                    continue
                }
                let source = try String(contentsOf: file, encoding: .utf8)
                problems += Self.findings(in: source).map { "\(relative):\($0)" }
            }
        }
        #expect(files > 200, "scanned only \(files) test files: wrong repo root?")
        #expect(sawAllowed == Self.allowed, "\(Self.allowed.subtracting(sawAllowed)) moved: update the guard")
        #expect(problems.isEmpty, """
            A test window ordered in by hand shows on the person's desktop (#883): build it as a `TestWindow` and \
            call `show()`/`showKey()` (off-screen, `isReleasedWhenClosed = false`):
            \(problems.joined(separator: "\n"))
            """)
    }

    // MARK: - The scanner

    @Test(arguments: [
        "window.orderFront(nil)",
        "made.orderFrontRegardless()",
        "if orderFront { window.makeKeyAndOrderFront(nil) }",
        "window.orderBack(nil)",
        "window.orderWindow(.above, relativeTo: 0)",
        "window.setIsVisible(true)",
    ])
    func anOrderingCallIsFlagged(source: String) {
        #expect(!Self.findings(in: source).isEmpty, Comment(rawValue: source))
    }

    @Test(arguments: [
        "window.show()",
        "// window.orderFront(nil)",
        "let s = \"makeKeyAndOrderFront(\"",
        "func show(orderFront: Bool = true) {}",
        "stand.show(orderFront: false)",
        "window.orderOut(nil)",
    ])
    func otherCallsPass(source: String) {
        #expect(Self.findings(in: source).isEmpty, Comment(rawValue: source))
    }

    @Test func findingsCarryTheirLine() {
        let source = """
            func f() {
                let window = NSWindow()
                window.orderFront(nil)
            }
            """
        #expect(Self.findings(in: source) == [3])
    }
}
