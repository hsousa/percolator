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
        return URL(fileURLWithPath: realpath(repo.path, nil).map { String(cString: $0) } ?? repo.path, isDirectory: true)
    }
}
