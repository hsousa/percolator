import Foundation
import Testing

/// No test calls `posix_spawn`/`posix_spawnp` itself (#692): only Core tests' `Support/TestSpawn.swift` may, with
/// `POSIX_SPAWN_CLOEXEC_DEFAULT`. A raw spawn with no attributes hands the child every non-CLOEXEC descriptor of the
/// test process (tests run in parallel in one), so a long-lived child keeps a peer a concurrent test just closed open
/// and that test's expected EPIPE never comes; it also catches `ManagedProcess`'s pipes between `pipe()` and their
/// CLOEXEC, which `SpawnGate` only orders against gated callers. Foundation's `Process` passes stdio only, so it is fine.
// 3 minutes: a repo scan grows with the repo (71 s on the 3-core CI runner, #1234).
@Suite(.timeLimit(.minutes(3)), .offThePool) struct SpawnInheritanceGuardTests {
    static let spawnCalls: Set<Substring> = ["posix_spawn", "posix_spawnp"]
    static let allowed = "packages/PercolatorCore/Tests/PercolatorCoreTests/Support/TestSpawn.swift"

    /// Lines calling `posix_spawn(`/`posix_spawnp(` outside comments and strings.
    static func findings(in source: String) -> [Int] {
        let tokens = SuiteTimeLimitGuardTests.tokens(of: LayeringGuardTests.blankingCommentsAndStrings(in: source))
        return tokens.indices.compactMap { index in
            guard spawnCalls.contains(tokens[index].text), index + 1 < tokens.count, tokens[index + 1].text == "(" else { return nil }
            return tokens[index].line
        }
    }

    // MARK: - The repo

    @Test func noTestSpawnsAChildThatInheritsItsDescriptors() throws {
        var files = 0
        var sawAllowed = false
        var problems: [String] = []
        for directory in CancellableWaitGuardTests.testDirectories {
            let root = LayeringGuardTests.repo.appending(path: directory, directoryHint: .isDirectory)
            for file in LayeringGuardTests.swiftFiles(under: root).sorted(by: { $0.path < $1.path }) {
                files += 1
                let relative = String(file.path.dropFirst(LayeringGuardTests.repo.path.count).trimmingPrefix("/"))
                if relative == Self.allowed {
                    sawAllowed = true
                    continue
                }
                let source = try String(contentsOf: file, encoding: .utf8)
                problems += Self.findings(in: source).map { "\(relative):\($0)" }
            }
        }
        #expect(files > 200, "scanned only \(files) test files: wrong repo root?")
        #expect(sawAllowed, "\(Self.allowed) moved: update the guard")
        #expect(problems.isEmpty, """
            A raw `posix_spawn` in a test leaks every non-CLOEXEC descriptor of the test process into the child, so a \
            concurrent test's closed socket or pipe stays open (#692): spawn through Core tests' `TestSpawn.spawn` \
            (or Foundation's `Process`):
            \(problems.joined(separator: "\n"))
            """)
    }

    // MARK: - The scanner

    @Test(arguments: [
        "posix_spawn(&pid, path, nil, nil, argv, environ)",
        "try #require(posix_spawn(&pid, \"/bin/sleep\", nil, nil, argv, environ) == 0)",
        "let r = Darwin.posix_spawnp(&pid, name, &actions, &attributes, argv, environ)",
    ])
    func aRawSpawnIsFlagged(source: String) {
        #expect(!Self.findings(in: source).isEmpty, Comment(rawValue: source))
    }

    @Test(arguments: [
        "let pid = try TestSpawn.spawn([\"/bin/sleep\", \"30\"])",
        "// posix_spawn(&pid, path, nil, nil, argv, environ)",
        "let s = \"posix_spawn(\"",
        "posix_spawnattr_init(&attributes)",
        "posix_spawn_file_actions_init(&actions)",
    ])
    func otherCallsPass(source: String) {
        #expect(Self.findings(in: source).isEmpty, Comment(rawValue: source))
    }

    @Test func findingsCarryTheirLine() {
        let source = """
            func f() throws {
                var pid: pid_t = 0
                _ = posix_spawn(&pid, "/bin/true", nil, nil, argv, environ)
            }
            """
        #expect(Self.findings(in: source) == [3])
    }
}
