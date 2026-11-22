import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A `FileService` over a `ManagerFixture` (its `repo` is a git repository with `README.md`). Every service here runs on a
/// `ManualClock` (#403): one never advanced can't time a caller out, however loaded the machine (the time limit bounds a
/// wrong wait); only the deadline tests advance theirs.
struct FileServiceRig {
    let f: ManagerFixture
    let service: FileService

    /// Tests that want real `git check-ignore` answers must not race the production 2 s fallback on a loaded machine (#277);
    /// only the test of that fallback uses a short timeout, with a fake runner.
    static let checkIgnoreTimeout: Duration = .seconds(60)

    static func make() async throws -> FileServiceRig {
        let f = try await ManagerFixture.make()
        return FileServiceRig(f: f, service: FileService(store: f.store, clock: ManualClock(), checkIgnoreTimeout: FileServiceRig.checkIgnoreTimeout))
    }

    /// A root session of a project over `path`.
    func home(of path: URL) async throws -> SessionID {
        let project = try await f.manager.addProject(path: path.path)
        return try await f.rootSession(in: project.id).id
    }

    func code(_ body: () async throws -> Void) async -> ProtocolError.Code? {
        do {
            try await body()
            return nil
        } catch let error as ProtocolError {
            return error.code
        } catch {
            return .internalError
        }
    }
}

@Suite(.timeLimit(.minutes(1))) struct FileServiceTests {
    @Test(.timeLimit(.minutes(1)))
    func theRootListsFoldersFirstWithDotfilesAndWithoutGit() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.home(of: rig.f.repo)
        try FileManager.default.createDirectory(at: rig.f.repo.appending(path: "Sources"), withIntermediateDirectories: true)
        try "x\n".write(to: rig.f.repo.appending(path: ".env"), atomically: true, encoding: .utf8)
        try "abc".write(to: rig.f.repo.appending(path: "b.txt"), atomically: true, encoding: .utf8)

        let entries = try await rig.service.list(session, path: "").entries
        #expect(entries.map(\.name) == ["Sources", ".env", "b.txt", "README.md"])
        #expect(entries[0] == FileEntry(name: "Sources", kind: .dir))
        #expect(entries.first { $0.name == "b.txt" }?.size == 3)
    }

    @Test(.timeLimit(.minutes(1)))
    func ignoredEntriesAreFlaggedIncludingFoldersAndTheirContents() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.home(of: rig.f.repo)
        let fm = FileManager.default
        try "build/\n*.log\n".write(to: rig.f.repo.appending(path: ".gitignore"), atomically: true, encoding: .utf8)
        try fm.createDirectory(at: rig.f.repo.appending(path: "build/out"), withIntermediateDirectories: true)
        try "x".write(to: rig.f.repo.appending(path: "build/out/a.o"), atomically: true, encoding: .utf8)
        try "x".write(to: rig.f.repo.appending(path: "run.log"), atomically: true, encoding: .utf8)

        let root = try await rig.service.list(session, path: "").entries
        #expect(root.first { $0.name == "build" }?.ignored == true)
        #expect(root.first { $0.name == "run.log" }?.ignored == true)
        #expect(root.first { $0.name == "README.md" }?.ignored == false)
        #expect(try await rig.service.list(session, path: "build").entries.allSatisfy(\.ignored))
    }

    @Test(.timeLimit(.minutes(1)))
    func aNonGitProjectListsWithNothingIgnored() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let plain = rig.f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        try "build/\n".write(to: plain.appending(path: ".gitignore"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: plain.appending(path: "build"), withIntermediateDirectories: true)
        let session = try await rig.home(of: plain)

        let entries = try await rig.service.list(session, path: "").entries
        #expect(entries.map(\.name) == ["build", ".gitignore"])
        #expect(entries.allSatisfy { !$0.ignored })
    }

    @Test(.timeLimit(.minutes(1)))
    func symlinksAreLeavesAndReadThroughTheirTarget() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.home(of: rig.f.repo)
        let fm = FileManager.default
        try fm.createSymbolicLink(atPath: rig.f.repo.appending(path: "readme-link").path, withDestinationPath: "README.md")
        try fm.createSymbolicLink(atPath: rig.f.repo.appending(path: "escape").path, withDestinationPath: rig.f.temp.url.path)
        try fm.createSymbolicLink(atPath: rig.f.repo.appending(path: "broken").path, withDestinationPath: "nope")

        let entries = try await rig.service.list(session, path: "").entries
        #expect(entries.first { $0.name == "readme-link" } == FileEntry(name: "readme-link", kind: .symlink))
        #expect(entries.first { $0.name == "escape" }?.kind == .symlink)
        #expect(try await rig.service.read(session, path: "readme-link") == .text("hello\n", truncated: false, size: 6))
        #expect(await rig.code { _ = try await rig.service.read(session, path: "escape") } == .outsideWorkspace)
        #expect(await rig.code { _ = try await rig.service.list(session, path: "escape").entries } == .outsideWorkspace)
        #expect(await rig.code { _ = try await rig.service.read(session, path: "broken") } == .notFound)
    }

    @Test(.timeLimit(.minutes(1)))
    func readAnswersTextAndRefusesFoldersAndEscapes() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.home(of: rig.f.repo)
        #expect(try await rig.service.read(session, path: "README.md") == .text("hello\n", truncated: false, size: 6))
        #expect(await rig.code { _ = try await rig.service.read(session, path: "") } == .invalidRequest)
        #expect(await rig.code { _ = try await rig.service.read(session, path: "../x") } == .outsideWorkspace)
        #expect(await rig.code { _ = try await rig.service.read(session, path: "/etc/hosts") } == .outsideWorkspace)
        #expect(await rig.code { _ = try await rig.service.read(session, path: "nope.txt") } == .notFound)
    }

    @Test(.timeLimit(.minutes(1)))
    func listingAFileIsInvalidAMissingFolderNotFoundAndALockedOnePermissionDenied() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.home(of: rig.f.repo)
        let locked = rig.f.repo.appending(path: "locked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        #expect(await rig.code { _ = try await rig.service.list(session, path: "README.md").entries } == .invalidRequest)
        #expect(await rig.code { _ = try await rig.service.list(session, path: "gone").entries } == .notFound)
        #expect(await rig.code { _ = try await rig.service.list(session, path: "locked").entries } == .permissionDenied)
        #expect(await rig.code { _ = try await rig.service.list(session, path: "a\0b").entries } == .invalidRequest)
    }

    @Test(.timeLimit(.minutes(1)))
    func anArchivedSessionIsRefusedAndAnUnknownOneIsNotFound() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let other = try await rig.f.rootSession(named: "other")
        _ = try await rig.f.manager.archiveSession(SessionArchiveParams(sessionID: other.id, removeWorktree: false, force: false))
        #expect(await rig.code { _ = try await rig.service.list(other.id, path: "").entries } == .invalidRequest)
        #expect(await rig.code { _ = try await rig.service.read(other.id, path: "README.md") } == .invalidRequest)
        let ghost = SessionID(host: ManagerFixture.host, local: "ghost")
        #expect(await rig.code { _ = try await rig.service.list(ghost, path: "").entries } == .notFound)
    }

    @Test(.timeLimit(.minutes(1)))
    func aWorktreeSessionListsItsOwnFolder() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let project = try await rig.f.manager.addProject(path: rig.f.repo.path)
        let created = try await rig.f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "wt", workspace: .newWorktree(branch: nil, baseRef: nil))
        ).session
        guard case let .worktree(path, _, _, _) = created.workspace else {
            Issue.record("expected a worktree")
            return
        }
        try "only here\n".write(to: URL(fileURLWithPath: path).appending(path: "wt.txt"), atomically: true, encoding: .utf8)
        #expect(try await rig.service.list(created.id, path: "").entries.contains { $0.name == "wt.txt" })
        let root = try await rig.f.rootSession(in: project.id)
        #expect(try await rig.service.list(root.id, path: "").entries.contains { $0.name == "wt.txt" } == false)
    }

    @Test func sortingPutsFoldersFirstInFinderOrder() {
        let sorted = FileService.sorted([
            FileEntry(name: "b.txt", kind: .file), FileEntry(name: "a10", kind: .dir), FileEntry(name: "A.txt", kind: .file),
            FileEntry(name: "a9", kind: .dir), FileEntry(name: "link", kind: .symlink),
        ])
        #expect(sorted.map(\.name) == ["a9", "a10", "A.txt", "b.txt", "link"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aListingOverTheCapKeepsTheFirstEntriesInDaemonOrderAndSaysSo() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let plain = rig.f.temp.url.appending(path: "big", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        let session = try await rig.home(of: plain)
        let names = ["z.txt", "b-dir", "a.txt", "c-dir", "m.txt"]
        let lister: @Sendable (URL) throws -> [DirectoryLister.Entry] = { _ in
            names.map { DirectoryLister.Entry(name: $0, isDirectory: $0.hasSuffix("-dir"), isSymlink: false, size: 1, isReadable: true) }
        }
        let capped = try await FileService(store: rig.f.store, clock: ManualClock(), maxListed: 3, lister: lister).list(session, path: "")
        #expect(capped.entries.map(\.name) == ["b-dir", "c-dir", "a.txt"])
        #expect(capped.truncated == true)
        let exact = try await FileService(store: rig.f.store, clock: ManualClock(), maxListed: 5, lister: lister).list(session, path: "")
        #expect(exact.entries.count == 5)
        #expect(exact.truncated == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aGitListingOverTheCapAsksCheckIgnoreOnlyAboutTheKeptEntries() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.home(of: rig.f.repo)
        try "*.log\n".write(to: rig.f.repo.appending(path: ".gitignore"), atomically: true, encoding: .utf8)
        try "x".write(to: rig.f.repo.appending(path: "a.log"), atomically: true, encoding: .utf8)
        try "x".write(to: rig.f.repo.appending(path: "z.log"), atomically: true, encoding: .utf8)
        let listing = try await FileService(store: rig.f.store, clock: ManualClock(), checkIgnoreTimeout: FileServiceRig.checkIgnoreTimeout, maxListed: 2).list(session, path: "")
        #expect(listing.entries.map(\.name) == [".gitignore", "a.log"])
        #expect(listing.entries.map(\.ignored) == [false, true])
        #expect(listing.truncated == true)
    }

    @Test func checkIgnoreOutputMapsBackToNames() {
        #expect(FileService.ignoredNames(fromCheckIgnore: "src/build/\0src/a.log\0", prefix: "src/") == ["build", "a.log"])
        #expect(FileService.ignoredNames(fromCheckIgnore: "", prefix: "").isEmpty)
    }

    // MARK: Edge paths

    @Test(.timeLimit(.minutes(1)))
    func gitFoldersAndSubmoduleGitFilesAreHiddenAtEveryDepth() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.home(of: rig.f.repo)
        let fm = FileManager.default
        try fm.createDirectory(at: rig.f.repo.appending(path: "vendor/lib"), withIntermediateDirectories: true)
        try "gitdir: ../../.git/modules/lib\n".write(to: rig.f.repo.appending(path: "vendor/lib/.git"), atomically: true, encoding: .utf8)
        try "x".write(to: rig.f.repo.appending(path: "vendor/lib/code.swift"), atomically: true, encoding: .utf8)

        #expect(try await rig.service.list(session, path: "").entries.contains { $0.name == ".git" } == false)
        #expect(try await rig.service.list(session, path: "vendor/lib").entries.map(\.name) == ["code.swift"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aNonGitProjectRunsNoGit() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let plain = rig.f.temp.url.appending(path: "plain2", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        try "x".write(to: plain.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        let spy = CheckIgnoreSpyRunner()
        let service = FileService(
            store: rig.f.store, clock: ManualClock(), computer: DiffComputer(git: Git(runner: spy)), checkIgnoreTimeout: FileServiceRig.checkIgnoreTimeout
        )
        let session = try await rig.home(of: plain)
        #expect(try await service.list(session, path: "").entries.map(\.name) == ["a.txt"])
        #expect(spy.checkIgnoreCalls.withLock { $0 } == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailingCheckIgnoreMeansNothingIsIgnored() async throws {
        for mode in [CheckIgnoreSpyRunner.Mode.exitOne, .fail] {
            let rig = try await FileServiceRig.make()
            defer { rig.f.temp.remove() }
            let spy = CheckIgnoreSpyRunner(mode: mode)
            let service = FileService(
            store: rig.f.store, clock: ManualClock(), computer: DiffComputer(git: Git(runner: spy)), checkIgnoreTimeout: FileServiceRig.checkIgnoreTimeout
        )
            let session = try await rig.home(of: rig.f.repo)
            let entries = try await service.list(session, path: "").entries
            #expect(entries.map(\.name) == ["README.md"])
            #expect(entries.allSatisfy { !$0.ignored })
            #expect(spy.checkIgnoreCalls.withLock { $0 } == 1)
        }
    }

    // MARK: One fresh listing per folder

    @Test(.timeLimit(.minutes(1)))
    func aBurstWhileAListingRunsSharesExactlyOneMoreListing() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let spy = CheckIgnoreSpyRunner(mode: .gated)
        defer { spy.gate.openForever() }
        let service = FileService(
            store: rig.f.store, clock: ManualClock(), computer: DiffComputer(git: Git(runner: spy)), checkIgnoreTimeout: FileServiceRig.checkIgnoreTimeout
        )
        let session = try await rig.home(of: rig.f.repo)
        let first = Task { try await service.list(session, path: "").entries }
        try #require(await pollUntil { spy.checkIgnoreCalls.withLock { $0 } == 1 })
        let burst = Task {
            try await withThrowingTaskGroup(of: [FileEntry].self) { group in
                for _ in 0..<5 { group.addTask { try await service.list(session, path: "").entries } }
                return try await group.reduce(into: []) { $0.append($1) }
            }
        }
        try #require(await pollUntil { await service.waiting(session, path: "") == 6 })
        spy.gate.open()
        spy.gate.open()
        let expected = try await first.value
        let results = try await burst.value
        #expect(results.count == 5)
        #expect(results.allSatisfy { $0 == expected })
        #expect(spy.checkIgnoreCalls.withLock { $0 } == 2)
        // Once finished, the next list is a fresh one.
        spy.gate.open()
        _ = try await service.list(session, path: "").entries
        #expect(spy.checkIgnoreCalls.withLock { $0 } == 3)
    }

    @Test(.timeLimit(.minutes(1)))
    func aCallerArrivingMidListingSeesTheChange() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let lister = GatedLister()
        defer { lister.release(10) }
        let service = FileService(store: rig.f.store, clock: ManualClock()) { try lister.list($0) }
        let session = try await rig.home(of: rig.f.repo)
        let first = Task { try await service.list(session, path: "").entries }
        try #require(await pollUntil { lister.calls == 1 })
        try "x".write(to: rig.f.repo.appending(path: "new.txt"), atomically: true, encoding: .utf8)
        let second = Task { try await service.list(session, path: "").entries }
        try #require(await pollUntil { await service.waiting(session, path: "") == 2 })
        lister.release()
        #expect(try await first.value.contains { $0.name == "new.txt" } == false)
        #expect(try await second.value.contains { $0.name == "new.txt" })
        #expect(lister.calls == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func aHungListingParksOneThreadAcrossRetriesThenListsFresh() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let lister = GatedLister()
        defer { lister.release(10) }
        let clock = ManualClock()
        let service = FileService(store: rig.f.store, clock: clock) { try lister.list($0) }
        let session = try await rig.home(of: rig.f.repo)
        for _ in 0..<2 {
            async let listing = service.list(session, path: "", timeout: 0.05)
            await clock.waitForSleepers(1)
            clock.advance(by: .milliseconds(50))
            do {
                _ = try await listing.entries
                Issue.record("expected a timeout")
            } catch let error as ProtocolError {
                #expect(error.code == .internalError)
                #expect(error.message == FileService.timeoutMessage)
            }
        }
        try #require(await pollUntil { lister.calls == 1 })
        #expect(await service.waiting(session, path: "") == 0)
        lister.release()
        #expect(try await service.list(session, path: "", timeout: 30).entries.map(\.name) == ["README.md"])
        #expect(lister.calls == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func aCancelledCallerReturnsAndTheSharedListingStillAnswersOthers() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let lister = GatedLister()
        defer { lister.release(10) }
        let service = FileService(store: rig.f.store, clock: ManualClock()) { try lister.list($0) }
        let session = try await rig.home(of: rig.f.repo)
        let first = Task { try await service.list(session, path: "").entries }
        try #require(await pollUntil { lister.calls == 1 })
        let second = Task { try await service.list(session, path: "", timeout: 30).entries }
        let third = Task { try await service.list(session, path: "", timeout: 30).entries }
        try #require(await pollUntil { await service.waiting(session, path: "") == 3 })
        second.cancel()
        await #expect(throws: CancellationError.self) { try await second.value }
        #expect(await service.waiting(session, path: "") == 2)
        lister.release()
        #expect(try await first.value.map(\.name) == ["README.md"])
        #expect(try await third.value.map(\.name) == ["README.md"])
        #expect(lister.calls == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSlowCheckIgnoreFallsBackToNothingIgnored() async throws {
        #expect(FileService.checkIgnoreTimeout < .seconds(FileService.timeoutSeconds))
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        try "*.log\n".write(to: rig.f.repo.appending(path: ".gitignore"), atomically: true, encoding: .utf8)
        try "x".write(to: rig.f.repo.appending(path: "run.log"), atomically: true, encoding: .utf8)
        let spy = CheckIgnoreSpyRunner(mode: .outlivesTimeout)
        let service = FileService(
            store: rig.f.store, clock: ManualClock(), computer: DiffComputer(git: Git(runner: spy)), timeout: 30, checkIgnoreTimeout: .milliseconds(50)
        )
        let session = try await rig.home(of: rig.f.repo)
        let entries = try await service.list(session, path: "").entries
        #expect(entries.map(\.name) == [".gitignore", "README.md", "run.log"])
        #expect(entries.allSatisfy { !$0.ignored })
        #expect(spy.checkIgnoreTimeouts.withLock { $0 } == [.milliseconds(50)])
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedListingClearsItsSlot() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let calls = Mutex(0)
        let service = FileService(store: rig.f.store, clock: ManualClock()) { url in
            let call = calls.withLock { count -> Int in
                count += 1
                return count
            }
            if call == 1 { throw ProtocolError(code: .permissionDenied, message: "locked") }
            return try DirectoryLister().list(url, foldersOnly: false, includeHidden: true)
        }
        let session = try await rig.home(of: rig.f.repo)
        #expect(await rig.code { _ = try await service.list(session, path: "").entries } == .permissionDenied)
        #expect(try await service.list(session, path: "").entries.map(\.name) == ["README.md"])
        #expect(calls.withLock { $0 } == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func equivalentPathsShareOneListing() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        try FileManager.default.createDirectory(at: rig.f.repo.appending(path: "src"), withIntermediateDirectories: true)
        try "x".write(to: rig.f.repo.appending(path: "src/a.swift"), atomically: true, encoding: .utf8)
        let lister = GatedLister()
        defer { lister.release(10) }
        let service = FileService(store: rig.f.store, clock: ManualClock()) { try lister.list($0) }
        let session = try await rig.home(of: rig.f.repo)
        let first = Task { try await service.list(session, path: "src").entries }
        try #require(await pollUntil { lister.calls == 1 })
        let slash = Task { try await service.list(session, path: "src/").entries }
        let dot = Task { try await service.list(session, path: "./src").entries }
        try #require(await pollUntil { await service.waiting(session, path: "src") == 3 })
        lister.release()
        let expected = [FileEntry(name: "a.swift", kind: .file, size: 1)]
        #expect(try await first.value == expected)
        #expect(try await slash.value == expected)
        #expect(try await dot.value == expected)
        #expect(lister.calls == 2)
    }

    @Test func normalizedPathsDropDotAndEmptyComponents() {
        #expect(Confinement.normalized("src/") == "src")
        #expect(Confinement.normalized("./src") == "src")
        #expect(Confinement.normalized("src//a/./b") == "src/a/b")
        #expect(Confinement.normalized(".") == "")
        #expect(Confinement.normalized("a/../b") == "a/../b")
        #expect(Confinement.normalized("/etc") == "/etc")
    }

    // MARK: Read

    @Test(.timeLimit(.minutes(1)))
    func aReadWithinTheDeadlineAnswers() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.home(of: rig.f.repo)
        let service = FileService(store: rig.f.store, clock: ManualClock(), timeout: 30)
        #expect(try await service.read(session, path: "README.md") == .text("hello\n", truncated: false, size: 6))
    }

    @Test(.timeLimit(.minutes(1)))
    func aHungReadAnswersWithTheTimeoutMessage() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let hang = DispatchSemaphore(value: 0)
        defer { hang.signal() }
        let clock = ManualClock()
        let service = FileService(store: rig.f.store, clock: clock, timeout: 0.05, reader: { _, _ in
            hang.wait()
            return .binary(size: 0)
        })
        let session = try await rig.home(of: rig.f.repo)
        async let content = service.read(session, path: "README.md")
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(50))
        do {
            _ = try await content
            Issue.record("expected a timeout")
        } catch let error as ProtocolError {
            #expect(error.code == .internalError)
            #expect(error.message == FileService.timeoutMessage)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func readingAFolderOrALinkToOneIsInvalid() async throws {
        let rig = try await FileServiceRig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.home(of: rig.f.repo)
        try FileManager.default.createDirectory(at: rig.f.repo.appending(path: "Sources"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: rig.f.repo.appending(path: "sources-link").path, withDestinationPath: "Sources")
        #expect(await rig.code { _ = try await rig.service.read(session, path: "Sources") } == .invalidRequest)
        #expect(await rig.code { _ = try await rig.service.read(session, path: "sources-link") } == .invalidRequest)
    }
}

/// Lists for real, then counts the call (so `calls` == n means n snapshots are taken: a change made after is missed by
/// them) and parks the first `blocked` calls until `release`.
private final class GatedLister: Sendable {
    private let count = Mutex(0)
    private let gate = DispatchSemaphore(value: 0)
    private let blocked: Int

    init(blocked: Int = 1) { self.blocked = blocked }

    var calls: Int { count.withLock { $0 } }

    func list(_ url: URL) throws -> [DirectoryLister.Entry] {
        let entries = try DirectoryLister().list(url, foldersOnly: false, includeHidden: true)
        let call = count.withLock { count -> Int in
            count += 1
            return count
        }
        if call <= blocked { gate.wait() }
        return entries
    }

    func release(_ times: Int = 1) { for _ in 0..<times { gate.signal() } }
}

/// An async semaphore: `wait` takes a permit or parks; `open` adds one (wakes the oldest waiter first).
final class CheckIgnoreGate: Sendable {
    private struct State {
        var permits = 0
        var waiters: [CheckedContinuation<Void, Never>] = []
        var forever = false
    }

    private let state = Mutex(State())

    func wait() async {
        await withCheckedContinuation { continuation in
            let go = state.withLock { state -> Bool in
                if state.forever { return true }
                guard state.permits == 0 else {
                    state.permits -= 1
                    return true
                }
                state.waiters.append(continuation)
                return false
            }
            if go { continuation.resume() }
        }
    }

    /// Every waiter now and later passes (test teardown: nothing stays parked).
    func openForever() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.forever = true
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume() }
    }

    func open() {
        let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
            guard !state.waiters.isEmpty else {
                state.permits += 1
                return nil
            }
            return state.waiters.removeFirst()
        }
        waiter?.resume()
    }
}

/// Wraps the real runner; counts `check-ignore` runs and can fail, exit 1, or park each one on `gate`.
final class CheckIgnoreSpyRunner: CommandRunning {
    /// `outlivesTimeout`: sleeps the timeout it was given, then throws `CommandTimedOut` (as `ProcessRunner` does).
    enum Mode: Sendable { case passthrough, exitOne, fail, gated, outlivesTimeout }

    let mode: Mode
    let checkIgnoreCalls = Mutex<Int>(0)
    let checkIgnoreTimeouts = Mutex<[Duration?]>([])
    let gate = CheckIgnoreGate()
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
        if arguments.contains("check-ignore") {
            checkIgnoreCalls.withLock { $0 += 1 }
            checkIgnoreTimeouts.withLock { $0.append(timeout) }
            switch mode {
            case .exitOne: return CommandResult(status: 1, stdout: "", stderr: "")
            case .fail: return CommandResult(status: 128, stdout: "", stderr: "fatal: boom")
            case .gated: await gate.wait()
            case .outlivesTimeout:
                let limit = timeout ?? .seconds(60)
                try await Task.sleep(for: limit)
                throw CommandTimedOut(timeout: limit)
            case .passthrough: break
            }
        }
        return try await base.run(
            executable, arguments: arguments, currentDirectory: currentDirectory, environment: environment, timeout: timeout, input: input
        )
    }
}
