import Testing
@testable import PercolatorCore

/// The subcommand a perf trace counts git spawns by (#626), past the read-only prefix's `-c` pairs.
@Suite(.timeLimit(.minutes(1))) struct GitSubcommandTests {
    @Test(arguments: [
        (["status", "--porcelain=v2"], "status"),
        (["-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "diff", "--no-ext-diff"], "diff"),
        (["-C", "/tmp/repo", "--no-pager", "rev-list", "--count"], "rev-list"),
        (["--git-dir", "/repo/.git", "--work-tree", "/repo", "--git-dir=/x", "status"], "status"),
        (["--namespace", "n", "--config-env", "a=B", "--super-prefix", "p/", "ls-files"], "ls-files"),
        (["-c", "a=b"], "git"),
        ([], "git"),
    ])
    func subcommand(arguments: [String], expected: String) {
        #expect(Git.subcommand(arguments) == expected)
    }
}
