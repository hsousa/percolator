import Foundation
import Synchronization
import Testing
@testable import PercolatorCore

/// Runs each command for real and records its arguments.
private final class RecordingProcessRunner: CommandRunning {
    private let runner = ProcessRunner()
    private let recorded = Mutex<[[String]]>([])

    var calls: [[String]] { recorded.withLock { $0 } }

    func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
    ) async throws -> CommandResult {
        try await run(executable, arguments: arguments, currentDirectory: currentDirectory, environment: environment, timeout: timeout, input: nil)
    }

    func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?, input: Data?
    ) async throws -> CommandResult {
        recorded.withLock { $0.append(arguments) }
        return try await runner.run(
            executable, arguments: arguments, currentDirectory: currentDirectory, environment: environment, timeout: timeout, input: input
        )
    }
}

/// Read-only daemon git never runs code a repo's own config names (#527, ADR 0007): a folder delivered with its `.git`
/// (archive, shared drive) could point `core.fsmonitor` or `core.hooksPath` at a script that `status` would run.
@Suite(.timeLimit(.minutes(1))) struct GitReadOnlyConfigTests {
    /// True when `arguments` sets both overrides as global options, before the subcommand.
    private static func neutralises(_ arguments: [String]) -> Bool {
        func setsBeforeSubcommand(_ value: String) -> Bool {
            guard let index = arguments.indices.first(where: { $0 + 1 < arguments.count && arguments[$0] == "-c" && arguments[$0 + 1] == value }) else {
                return false
            }
            return arguments[..<index].allSatisfy { $0.hasPrefix("-") || $0.contains("=") }
        }
        return setsBeforeSubcommand("core.fsmonitor=false") && setsBeforeSubcommand("core.hooksPath=/dev/null")
    }

    @Test func diffComputerReadsCarryTheOverrides() async throws {
        let stub = StubRunner(status: 0, stdout: "")
        _ = try await DiffComputer(git: Git(runner: stub)).read(["status", "--porcelain=v2"], in: URL(fileURLWithPath: "/repo"))
        let call = try #require(stub.calls.first)
        #expect(Self.neutralises(call.arguments))
    }

    @Test func worktreeServiceReadsCarryTheOverrides() async throws {
        let stub = StubRunner(status: 0, stdout: "")
        let service = WorktreeService(git: Git(runner: stub))
        let repo = URL(fileURLWithPath: "/repo")
        _ = await service.isRepository(repo)
        _ = try await service.repositoryRoot(repo)
        _ = try await service.list(repository: repo)
        _ = try await service.currentBranch(worktree: repo)
        _ = try await service.localBranches(repository: repo)
        _ = try await service.branchExists(repository: repo, branch: "main")
        _ = try await service.isBranchMerged(repository: repo, branch: "main")  // tip, then merge-base against HEAD
        _ = await service.mergeTargets(baseRef: "main", repository: repo)  // four rev-parse lookups (#656)
        _ = try await service.hasUncommittedChanges(repo)
        _ = try await service.headCommit(of: repo)
        _ = await service.isTracked(repo.appending(path: "a.txt"), repository: repo)
        let calls = stub.calls
        #expect(calls.count == 15)
        for call in calls {
            #expect(Self.neutralises(call.arguments), "\(call.arguments)")
        }
    }

    @Test func gitExcludeReadsCarryTheOverrides() async throws {
        let ignored = StubRunner(status: 0, stdout: "")
        try await GitExclude.ensureLocalFileExcluded(root: URL(fileURLWithPath: "/repo"), git: Git(runner: ignored))
        let missing = StubRunner(status: 0, stdout: "/nonexistent-percolator-527/info/exclude\n")
        try await GitExclude.removeIconExclude(root: URL(fileURLWithPath: "/repo"), git: Git(runner: missing))
        let calls = ignored.calls + missing.calls
        #expect(calls.map { $0.arguments.contains("check-ignore") || $0.arguments.contains("rev-parse") } == [true, true])
        for call in calls {
            #expect(Self.neutralises(call.arguments), "\(call.arguments)")
        }
    }

    @Test func copyWorkingStateDiffSkipsTextconv() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let source = try await GitFixture.makeRepository(in: temp.url, name: "source")
        let destination = try await GitFixture.makeRepository(in: temp.url, name: "destination")
        let recorder = RecordingProcessRunner()
        try await WorktreeService(git: Git(runner: recorder)).copyWorkingState(
            from: source, to: destination, patchDirectory: temp.url
        )
        let diff = try #require(recorder.calls.first { $0.contains("diff") })
        #expect(Self.neutralises(diff))
        #expect(diff.contains("--no-ext-diff") && diff.contains("--no-textconv"))
        let listing = try #require(recorder.calls.first { $0.contains("ls-files") })
        #expect(Self.neutralises(listing))
    }

    /// Mutating calls keep the repo's hooks: a `post-checkout` hook is the repo's to run on `worktree add`.
    @Test func mutatingCallsKeepTheRepoConfig() async throws {
        let stub = StubRunner(status: 0, stdout: "")
        let service = WorktreeService(git: Git(runner: stub))
        let repo = URL(fileURLWithPath: "/repo")
        try await service.remove(repository: repo, path: URL(fileURLWithPath: "/wt/a"), force: true)
        try await service.prune(repository: repo)
        try await service.deleteBranch(repository: repo, branch: "a", force: true)
        let temp = try TempDir()
        defer { temp.remove() }
        try await service.add(repository: repo, path: temp.url.appending(path: "wt/b"), branch: "b", baseRef: "HEAD")
        #expect(stub.calls.count == 4)
        for call in stub.calls {
            #expect(!call.arguments.contains("core.hooksPath=/dev/null"), "\(call.arguments)")
            #expect(!call.arguments.contains("core.fsmonitor=false"), "\(call.arguments)")
        }
    }

    /// A planted `core.fsmonitor` script: plain `git status` runs it (the fixture works), the daemon's reads never do.
    @Test func plantedFsmonitorNeverRunsFromDaemonReads() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        let hook = temp.url.appending(path: "hooks/fsmonitor")
        try FakeExecutable.install("#!/bin/sh\ntouch \"$(dirname \"$0\")/fsmonitor-ran\"\nexit 1\n", at: hook)
        let marker = temp.url.appending(path: "hooks/fsmonitor-ran")
        let git = Git()
        try await git.run(["config", "core.fsmonitor", hook.path], in: repo)
        try "changed\n".write(to: repo.appending(path: "README.md"), atomically: true, encoding: .utf8)

        try await git.run(["status", "--porcelain"], in: repo)
        try #require(FileManager.default.fileExists(atPath: marker.path), "fixture: git status should run core.fsmonitor")
        try FileManager.default.removeItem(at: marker)

        let service = WorktreeService(git: git)
        #expect(try await service.hasUncommittedChanges(repo))
        #expect(await service.isTracked(repo.appending(path: "README.md"), repository: repo))
        _ = try await DiffComputer(git: git).read(["status", "--porcelain=v2", "--branch"], in: repo)
        _ = try await DiffComputer(git: git).read(["diff", "--numstat", "HEAD"], in: repo)
        try await GitExclude.ensureLocalFileExcluded(root: repo, git: git)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }
}
