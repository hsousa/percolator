import Foundation
import Testing
@testable import PercolatorCore

/// A fake parked in `#waitfile` whose test run was killed (it is reparented to launchd) ends by itself instead of
/// looping forever: nothing would ever touch its file.
@Suite(.timeLimit(.minutes(1))) struct FakeOrphanTests {
    /// Starts `executable` in the background of a shell that exits at once (so the fake is orphaned) and returns its pid.
    private static func orphan(_ executable: URL, environment: [String: String]) async throws -> pid_t {
        var env = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        env["FAKE"] = executable.path
        let result = try await ProcessRunner().run(
            URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", #""$FAKE" </dev/null >/dev/null 2>&1 & echo $!"#],
            currentDirectory: nil, environment: env, timeout: .seconds(30)
        )
        return try #require(pid_t(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    private static func isGone(_ pid: pid_t) async -> Bool {
        await TerminalProbe.eventually(timeout: .seconds(20)) { kill(pid, 0) != 0 && errno == ESRCH }
    }

    @Test func anOrphanedClaudeWaitingForAFileExits() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fake = try FakeClaude.make(in: temp.url)
        try fake.enqueue(["#waitfile never"])
        let pid = try await Self.orphan(fake.executable, environment: fake.environment)
        #expect(await Self.isGone(pid))
    }

    @Test func anOrphanedCodexWaitingForAFileExits() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fake = try FakeCodex.make(in: temp.url)
        try fake.enqueue(["#waitfile never"])
        let pid = try await Self.orphan(fake.executable, environment: fake.environment)
        #expect(await Self.isGone(pid))
    }
}
