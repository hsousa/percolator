import Darwin
import Foundation
@testable import Slots
import SlotsClient
import Testing

@Suite(.timeLimit(.minutes(1))) struct WorkspaceIdentityTests {
    let temp = TempRoot()

    /// `realpath` of the temp root (`/var/folders/…` is `/private/var/folders/…`).
    var base: URL { URL(fileURLWithPath: WorkspaceIdentity.canonicalPath(temp.url.path)) }

    /// Runs git and waits for it by suspending (never `waitUntilExit`: it blocks a pool thread and ignores the time limit).
    /// Cancelled: terminates git and throws.
    func git(_ arguments: [String], in directory: URL) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "init.defaultBranch=main"] + arguments
        process.currentDirectoryURL = directory
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let (exited, continuation) = AsyncStream<Never>.makeStream()
        process.terminationHandler = { _ in continuation.finish() }
        try process.run()
        for await _ in exited {}
        if process.isRunning {
            process.terminate()
            throw CancellationError()
        }
        #expect(process.terminationStatus == 0, "git \(arguments)")
    }

    func makeRepo(_ name: String) async throws -> URL {
        let repo = base.appending(path: name)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try await git(["init", "-q"], in: repo)
        try await git(["commit", "-q", "--allow-empty", "-m", "init"], in: repo)
        return repo
    }

    @Test func mainCheckout() async throws {
        let repo = try await makeRepo("myproj")
        let sub = repo.appending(path: "a/b")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        #expect(WorkspaceIdentity.detect(from: repo) == WorkspaceIdentity(project: "myproj", worktree: repo.path))
        #expect(WorkspaceIdentity.detect(from: sub) == WorkspaceIdentity(project: "myproj", worktree: repo.path))
    }

    @Test func linkedWorktree() async throws {
        let repo = try await makeRepo("myproj")
        let worktree = base.appending(path: "wts/feature-1")
        try await git(["worktree", "add", "-q", "-b", "f1", worktree.path], in: repo)
        let sub = worktree.appending(path: "deep")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        #expect(WorkspaceIdentity.detect(from: worktree) == WorkspaceIdentity(project: "myproj", worktree: worktree.path))
        #expect(WorkspaceIdentity.detect(from: sub) == WorkspaceIdentity(project: "myproj", worktree: worktree.path))
    }

    @Test func noRepo() throws {
        let dir = base.appending(path: "plain/dir")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        #expect(WorkspaceIdentity.detect(from: dir) == WorkspaceIdentity(project: "dir", worktree: dir.path))
    }

    @Test func symlinkedCwdCanonicalized() async throws {
        let repo = try await makeRepo("real")
        let link = base.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: repo)
        #expect(WorkspaceIdentity.detect(from: link) == WorkspaceIdentity(project: "real", worktree: repo.path))
        // The unresolved temp path (through /var → /private/var) resolves too.
        let unresolved = temp.url.appending(path: "real")
        #expect(WorkspaceIdentity.detect(from: unresolved).worktree == repo.path)
    }

    @Test func gitFileWithoutCommondirUsesWorktreeName() throws {
        // A submodule-style `.git` file whose gitdir has no `commondir`.
        let gitdir = base.appending(path: "modules/sub")
        try FileManager.default.createDirectory(at: gitdir, withIntermediateDirectories: true)
        let checkout = base.appending(path: "checkout/sub")
        try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
        try Data("gitdir: ../../modules/sub\n".utf8).write(to: checkout.appending(path: ".git"))
        #expect(WorkspaceIdentity.detect(from: checkout) == WorkspaceIdentity(project: "sub", worktree: checkout.path))
    }

    @Test func bareRepoWorktreeUsesBareName() throws {
        let bare = base.appending(path: "proj.git")
        let gitdir = bare.appending(path: "worktrees/wt")
        try FileManager.default.createDirectory(at: gitdir, withIntermediateDirectories: true)
        try Data("../..\n".utf8).write(to: gitdir.appending(path: "commondir"))
        let checkout = base.appending(path: "wt")
        try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
        try Data("gitdir: \(gitdir.path)\n".utf8).write(to: checkout.appending(path: ".git"))
        #expect(WorkspaceIdentity.detect(from: checkout) == WorkspaceIdentity(project: "proj", worktree: checkout.path))
    }

    @Test func garbageGitFileFallsBackToWorktreeName() throws {
        let checkout = base.appending(path: "odd")
        try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
        try Data(repeating: 0xFF, count: 200_000).write(to: checkout.appending(path: ".git"))
        #expect(WorkspaceIdentity.detect(from: checkout) == WorkspaceIdentity(project: "odd", worktree: checkout.path))
    }

    @Test func aMainCheckoutAndALinkedWorktreeAreCheckoutRootsTheirSubdirectoriesAreNot() async throws {
        let repo = try await makeRepo("myproj")
        let worktree = repo.appending(path: ".claude/worktrees/x")
        try await git(["worktree", "add", "-q", "-b", "x", worktree.path], in: repo)
        #expect(WorkspaceIdentity.isCheckoutRoot(repo.path))
        #expect(WorkspaceIdentity.isCheckoutRoot(worktree.path))
        #expect(!WorkspaceIdentity.isCheckoutRoot(repo.appending(path: ".claude").path))
        #expect(!WorkspaceIdentity.isCheckoutRoot(base.appending(path: "nonexistent").path))
    }

    @Test func aSubmoduleOrUnreadableGitFileIsNoCheckoutRoot() throws {
        let gitdir = base.appending(path: "modules/sub")
        try FileManager.default.createDirectory(at: gitdir, withIntermediateDirectories: true)
        let submodule = base.appending(path: "checkout/sub")
        try FileManager.default.createDirectory(at: submodule, withIntermediateDirectories: true)
        try Data("gitdir: ../../modules/sub\n".utf8).write(to: submodule.appending(path: ".git"))
        let odd = base.appending(path: "odd")
        try FileManager.default.createDirectory(at: odd, withIntermediateDirectories: true)
        try Data("not a gitdir line\n".utf8).write(to: odd.appending(path: ".git"))
        #expect(!WorkspaceIdentity.isCheckoutRoot(submodule.path))
        #expect(!WorkspaceIdentity.isCheckoutRoot(odd.path))
    }

    @Test func missingCwdStillYieldsIdentity() {
        let identity = WorkspaceIdentity.detect(from: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)/x"))
        #expect(identity.project == "x")
        #expect(identity.worktree.hasSuffix("/x"))
    }
}
