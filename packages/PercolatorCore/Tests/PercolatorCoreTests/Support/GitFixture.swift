import Foundation
@testable import PercolatorCore

enum GitFixture {
    /// Creates a repo on branch `main` with one commit. Signing and hooks are disabled so a
    /// developer's global git config can't break tests.
    static func makeRepository(in directory: URL, name: String = "repo") async throws -> URL {
        let repo = directory.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        let git = Git()
        try await git.run(["init", "-b", "main"], in: repo)
        try "hello\n".write(to: repo.appending(path: "README.md"), atomically: true, encoding: .utf8)
        try await git.run(["add", "."], in: repo)
        try await git.run([
            "-c", "user.name=Percolator", "-c", "user.email=percolator@example.com",
            "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null",
            "commit", "-m", "init",
        ], in: repo)
        return repo.canonicalized
    }
}

extension GitFixture {
    /// Runs git with an identity and without signing or hooks, so a developer's global config can't interfere.
    @discardableResult
    static func git(_ arguments: [String], in repo: URL) async throws -> String {
        try await Git().run([
            "-c", "user.name=Percolator", "-c", "user.email=percolator@example.com",
            "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null",
        ] + arguments, in: repo)
    }

    /// Writes in place, never atomically: an atomic write creates a sibling `<name>.sb-…` temp file that a diff computed
    /// concurrently (a test rewriting a file while the daemon watches it) lists as untracked (#499).
    static func write(_ text: String, to name: String, in repo: URL) throws {
        let url = repo.appending(path: name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// Gives `repo` a bare remote `origin` (a sibling folder) and pushes `main` to it, tracking `origin/main`.
    static func addOrigin(to repo: URL) async throws {
        let remote = repo.deletingLastPathComponent().appending(path: "\(repo.lastPathComponent)-origin.git", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        try await git(["init", "--bare", "-b", "main"], in: remote)
        try await git(["remote", "add", "origin", remote.path], in: repo)
        try await git(["push", "-u", "origin", "main"], in: repo)
    }

    /// Commits a new file `name` in `repo` (a checkout or worktree).
    static func commitFile(_ name: String, in repo: URL) async throws {
        try write("\(name)\n", to: name, in: repo)
        try await commitAll(name, in: repo)
    }

    static func commitAll(_ message: String, in repo: URL) async throws {
        try await git(["add", "-A"], in: repo)
        try await git(["commit", "-m", message], in: repo)
    }
}
