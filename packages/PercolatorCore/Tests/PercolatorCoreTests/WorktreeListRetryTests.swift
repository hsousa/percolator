import Foundation
import Synchronization
import Testing
@testable import PercolatorCore

/// `git worktree list` exits 128 when a concurrent `worktree prune` or remove deletes an entry it is reading (#1335).
@Suite(.timeLimit(.minutes(1))) struct WorktreeListRetryTests {
    /// Answers each run with the next of `results`, the last one for good.
    private final class ScriptedRunner: CommandRunning {
        private let state: Mutex<(results: [CommandResult], runs: Int)>

        init(_ results: [CommandResult]) { state = Mutex((results, 0)) }

        var runs: Int { state.withLock { $0.runs } }

        func run(
            _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
        ) async throws -> CommandResult {
            state.withLock {
                $0.runs += 1
                return $0.results.count > 1 ? $0.results.removeFirst() : $0.results[0]
            }
        }
    }

    private static let listed = CommandResult(status: 0, stdout: "worktree /repo\0HEAD abc\0branch refs/heads/main\0\0", stderr: "")

    private static func failure(_ stderr: String) -> CommandResult { CommandResult(status: 128, stdout: "", stderr: stderr) }

    private func list(_ runner: ScriptedRunner) async throws -> [WorktreeInfo] {
        try await WorktreeService(git: Git(runner: runner)).list(repository: URL(fileURLWithPath: "/repo"))
    }

    @Test(arguments: [
        "fatal: Invalid path '/repo/.git/worktrees': No such file or directory",
        "fatal: failed to read .git/worktrees/wt3/commondir: Undefined error: 0",
        "fatal: failed to read '.git/worktrees/wt1/locked': No such file or directory",
    ])
    func anEntryRemovedWhileBeingReadIsReadAgain(stderr: String) async throws {
        let runner = ScriptedRunner([Self.failure(stderr), Self.failure(stderr), Self.listed])
        #expect(try await list(runner).map(\.path) == ["/repo"])
        #expect(runner.runs == 3)
    }

    @Test func aFailureThatStaysIsThrownAfterAFewTries() async throws {
        let runner = ScriptedRunner([Self.failure("fatal: failed to read .git/worktrees/wt3/commondir: Permission denied")])
        await #expect(throws: GitError.self) { try await list(runner) }
        #expect(runner.runs == WorktreeService.listAttempts)
    }

    @Test func anyOtherFailureIsThrownAtOnce() async throws {
        let runner = ScriptedRunner([Self.failure("fatal: not a git repository (or any of the parent directories): .git")])
        await #expect(throws: GitError.self) { try await list(runner) }
        #expect(runner.runs == 1)
    }
}
