import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Counts every git run; optionally answers `ls-files` with a timeout or a failure.
final class SearchSpyRunner: CommandRunning {
    enum Mode: Sendable { case passthrough, timeout, fail }

    let mode: Mode
    let calls = Mutex<Int>(0)
    private let base = ProcessRunner()

    init(mode: Mode = .passthrough) { self.mode = mode }

    func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
    ) async throws -> CommandResult {
        try await run(executable, arguments: arguments, currentDirectory: currentDirectory, environment: environment, timeout: timeout, input: nil)
    }

    func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?, input: Data?
    ) async throws -> CommandResult {
        calls.withLock { $0 += 1 }
        if arguments.contains("ls-files") {
            switch mode {
            case .timeout: throw CommandTimedOut(timeout: timeout ?? .seconds(10))
            case .fail: return CommandResult(status: 128, stdout: "", stderr: "fatal: boom")
            case .passthrough: break
            }
        }
        return try await base.run(
            executable, arguments: arguments, currentDirectory: currentDirectory, environment: environment, timeout: timeout, input: input
        )
    }
}

@Suite(.timeLimit(.minutes(1))) struct FileSearchTests {
    @Test func ranksNamePrefixThenNameContainsThenPathContainsIgnoringCase() {
        let paths = ["docs/Mainframe.md", "Sources/domain.swift", "main/x.txt", "Sources/Main.swift", "README.md"]
        #expect(FileSearch.rank(paths, query: "main") == ["docs/Mainframe.md", "Sources/Main.swift", "Sources/domain.swift", "main/x.txt"])
    }

    @Test func rankKeepsFinderOrderWithinATier() {
        #expect(FileSearch.rank(["a10.txt", "a2.txt", "a1.txt"], query: "a") == ["a1.txt", "a2.txt", "a10.txt"])
    }

    @Test func namesThatCompareEqualKeepAStableByteOrder() {
        for input in [["a01", "a1", "A1", "a1"], ["a1", "A1", "a1", "a01"], ["A1", "a01", "a1", "a1"]] {
            #expect(FileSearch.rank(input, query: "a") == FileSearch.rank(["a1", "a1", "A1", "a01"], query: "a"))
        }
    }

    @Test func theWalkLimitIsTwentyThousand() {
        #expect(FileSearch.maxWalkEntries == 20_000)
    }

    @Test func theWalkSkipsHiddenFoldersKeepsDotfilesAndStopsAtItsLimit() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fm = FileManager.default
        try fm.createDirectory(at: temp.url.appending(path: ".cache"), withIntermediateDirectories: true)
        try "x".write(to: temp.url.appending(path: ".cache/hidden.txt"), atomically: true, encoding: .utf8)
        try fm.createDirectory(at: temp.url.appending(path: "a/b"), withIntermediateDirectories: true)
        try "x".write(to: temp.url.appending(path: "a/b/deep.txt"), atomically: true, encoding: .utf8)
        try "x".write(to: temp.url.appending(path: ".env"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: temp.url.appending(path: "loop").path, withDestinationPath: temp.url.path)

        #expect(Set(FileSearch.walk(temp.url, limit: 100)) == [".env", "a/b/deep.txt", "loop"])
        // Breadth first: with room for the root's 4 entries only, nothing below it is reached.
        #expect(Set(FileSearch.walk(temp.url, limit: 4)) == [".env", "loop"])
    }

    // chmod 000 is ignored by root: nothing to assert then.
    @Test(.enabled(if: geteuid() != 0))
    func anUnreadableSubfolderIsSkippedNotFatal() throws {
        let temp = try TempDir()
        let locked = temp.url.appending(path: "locked")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            temp.remove()
        }
        let fm = FileManager.default
        try fm.createDirectory(at: locked, withIntermediateDirectories: true)
        try "x".write(to: locked.appending(path: "secret.txt"), atomically: true, encoding: .utf8)
        try "x".write(to: temp.url.appending(path: "ok.txt"), atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)

        #expect(Set(FileSearch.walk(temp.url, limit: 100)) == ["ok.txt"])
    }

    @Test(.timeLimit(.minutes(1)))
    func gitSearchListsTrackedAndUntrackedButNotIgnoredOrDeletedFiles() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.home(of: rig.f.repo)
        try "build/\n".write(to: rig.f.repo.appending(path: ".gitignore"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: rig.f.repo.appending(path: "build"), withIntermediateDirectories: true)
        try "x".write(to: rig.f.repo.appending(path: "build/readme-copy.md"), atomically: true, encoding: .utf8)
        try "x".write(to: rig.f.repo.appending(path: "readme.txt"), atomically: true, encoding: .utf8)
        try "x".write(to: rig.f.repo.appending(path: "Gone.md"), atomically: true, encoding: .utf8)
        try await GitFixture.git(["add", "Gone.md"], in: rig.f.repo)
        try FileManager.default.removeItem(at: rig.f.repo.appending(path: "Gone.md"))

        let result = try await rig.service.search(session, query: "README")
        #expect(result == FileSearchResult(paths: ["README.md", "readme.txt"], truncated: false))
        #expect(try await rig.service.search(session, query: "gone").paths.isEmpty)
        #expect(try await rig.service.search(session, query: "  ") == FileSearchResult(paths: [], truncated: false))
    }

    @Test(.timeLimit(.minutes(1)))
    func gitSearchParsesNamesWithSpacesUnicodeAndNewlines() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.home(of: rig.f.repo)
        for name in ["weird one.txt", "weird café.txt", "weird\nline.txt"] {
            try "x".write(to: rig.f.repo.appending(path: name), atomically: true, encoding: .utf8)
        }
        let result = try await rig.service.search(session, query: "weird")
        #expect(Set(result.paths) == ["weird one.txt", "weird café.txt", "weird\nline.txt"])
        #expect(result.paths.count == 3)
    }

    @Test(.timeLimit(.minutes(1)))
    func aConflictedPathAppearsOnce() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let repo = rig.f.repo
        let session = try await rig.home(of: repo)
        try await GitFixture.git(["checkout", "-b", "other"], in: repo)
        try GitFixture.write("other\n", to: "README.md", in: repo)
        try await GitFixture.commitAll("other", in: repo)
        try await GitFixture.git(["checkout", "main"], in: repo)
        try GitFixture.write("main\n", to: "README.md", in: repo)
        try await GitFixture.commitAll("main", in: repo)
        await #expect(throws: GitError.self) { try await GitFixture.git(["merge", "other"], in: repo) }
        // The premise: the index lists the unmerged path once per stage.
        let listed = try await GitFixture.git(["ls-files", "-c", "-z"], in: repo).split(separator: "\0").filter { $0 == "README.md" }
        #expect(listed.count == 3)

        #expect(try await rig.service.search(session, query: "README").paths == ["README.md"])
    }

    @Test(.timeLimit(.minutes(1)))
    func anUntrackedNestedRepoAndASubmoduleAreNotResults() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let repo = rig.f.repo
        let session = try await rig.home(of: repo)
        let inner = repo.appending(path: "inner", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try await GitFixture.git(["init", "-b", "main"], in: inner)
        try GitFixture.write("x", to: "file.txt", in: inner)
        let other = try await GitFixture.makeRepository(in: rig.f.temp.url, name: "sub-source")
        try await GitFixture.git(["-c", "protocol.file.allow=always", "submodule", "add", other.path, "vendor"], in: repo)

        #expect(try await rig.service.search(session, query: "inner").paths.isEmpty)
        #expect(try await rig.service.search(session, query: "vendor").paths.isEmpty)
        #expect(try await rig.service.search(session, query: "gitmodules").paths == [".gitmodules"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aBlankQueryRunsNoGit() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let spy = SearchSpyRunner()
        let service = FileService(store: f.store, clock: ManualClock(), computer: DiffComputer(git: Git(runner: spy)))
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.rootSession(in: project.id).id
        let before = spy.calls.withLock { $0 }
        #expect(try await service.search(session, query: " \n\t ") == FileSearchResult(paths: [], truncated: false))
        #expect(spy.calls.withLock { $0 } == before)
    }

    @Test(.timeLimit(.minutes(1)))
    func aGitTimeoutIsAnInternalError() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = FileService(store: f.store, clock: ManualClock(), computer: DiffComputer(git: Git(runner: SearchSpyRunner(mode: .timeout))))
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.rootSession(in: project.id).id
        let rig = FileServiceRig(f: f, service: service)
        #expect(await rig.code { _ = try await service.search(session, query: "read") } == .internalError)
    }

    @Test(.timeLimit(.minutes(1)))
    func aGitFailureIsGitFailed() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = FileService(store: f.store, clock: ManualClock(), computer: DiffComputer(git: Git(runner: SearchSpyRunner(mode: .fail))))
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.rootSession(in: project.id).id
        let rig = FileServiceRig(f: f, service: service)
        #expect(await rig.code { _ = try await service.search(session, query: "read") } == .gitFailed)
    }

    @Test(.timeLimit(.minutes(1)))
    func aNonGitWorkspaceIsWalkedSkippingHiddenFoldersAndLinksButKeepingDotfiles() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let plain = rig.f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: plain.appending(path: ".hidden"), withIntermediateDirectories: true)
        try "x".write(to: plain.appending(path: ".hidden/note.txt"), atomically: true, encoding: .utf8)
        try fm.createDirectory(at: plain.appending(path: "sub"), withIntermediateDirectories: true)
        try "x".write(to: plain.appending(path: "sub/note-two.txt"), atomically: true, encoding: .utf8)
        try "x".write(to: plain.appending(path: ".note-env"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: plain.appending(path: "note-loop").path, withDestinationPath: plain.path)
        let session = try await rig.home(of: plain)

        let result = try await rig.service.search(session, query: "note")
        // Prefix tier (Finder order, full path): note-loop, sub/note-two.txt; contains tier: .note-env.
        #expect(result.paths == ["note-loop", "sub/note-two.txt", ".note-env"])
        #expect(!result.truncated)
    }

    @Test(.timeLimit(.minutes(1)))
    func foldersAreNotResults() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.home(of: rig.f.repo)
        try FileManager.default.createDirectory(at: rig.f.repo.appending(path: "Sources"), withIntermediateDirectories: true)
        try "x".write(to: rig.f.repo.appending(path: "Sources/a.swift"), atomically: true, encoding: .utf8)
        // The folder's own name matches, but only the file inside it is a result (via the path tier).
        #expect(try await rig.service.search(session, query: "Sources").paths == ["Sources/a.swift"])
    }

    @Test(.timeLimit(.minutes(1)))
    func moreThanFiveHundredMatchesAreCutAndMarkedTruncated() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let plain = rig.f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        for index in 0 ..< 501 { try "".write(to: plain.appending(path: "item\(index).txt"), atomically: false, encoding: .utf8) }
        let session = try await rig.home(of: plain)

        let result = try await rig.service.search(session, query: "item")
        #expect(result.paths.count == FileSearchResult.maxPaths)
        #expect(result.truncated)
        #expect(result.paths.first == "item0.txt")
    }

    @Test(.timeLimit(.minutes(1)))
    func exactlyFiveHundredMatchesAreNotTruncated() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let plain = rig.f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        for index in 0 ..< 500 { try "".write(to: plain.appending(path: "item\(index).txt"), atomically: false, encoding: .utf8) }
        let session = try await rig.home(of: plain)

        let result = try await rig.service.search(session, query: "item")
        #expect(result.paths.count == 500)
        #expect(!result.truncated)
    }

    @Test(.timeLimit(.minutes(1)))
    func aWorktreeSessionSearchesItsWorktree() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let project = try await rig.f.manager.addProject(path: rig.f.repo.path)
        let created = try await rig.f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "wt", workspace: .newWorktree(branch: "wt-branch", baseRef: nil))
        )
        guard case .worktree(let path, _, _, _) = created.session.workspace else {
            Issue.record("expected a worktree session")
            return
        }
        try "x".write(to: URL(fileURLWithPath: path).appending(path: "only-in-worktree.txt"), atomically: true, encoding: .utf8)

        #expect(try await rig.service.search(created.session.id, query: "only-in").paths == ["only-in-worktree.txt"])
        let root = try await rig.f.rootSession(in: project.id)
        #expect(try await rig.service.search(root.id, query: "only-in").paths.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func searchRefusesAnArchivedSession() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let other = try await rig.f.rootSession(named: "other")
        _ = try await rig.f.manager.archiveSession(SessionArchiveParams(sessionID: other.id, removeWorktree: false, force: false))
        #expect(await rig.code { _ = try await rig.service.search(other.id, query: "a") } == .invalidRequest)
    }

    @Test(.timeLimit(.minutes(1)))
    func searchOfAnUnknownSessionIsNotFound() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let unknown = SessionID(host: ManagerFixture.host, local: "nope")
        #expect(await rig.code { _ = try await rig.service.search(unknown, query: "a") } == .notFound)
    }
}
