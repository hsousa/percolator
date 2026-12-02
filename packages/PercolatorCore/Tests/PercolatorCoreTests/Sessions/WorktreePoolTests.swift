import Foundation
import PercolatorProtocol
@_spi(Testing) import PercolatorStore
import Testing
@testable import PercolatorCore

/// The worktree pool (#748, ADR 0015): stable `ptr-NN` slots released at archive and recycled by the next create.
@Suite(.timeLimit(.minutes(1))) struct WorktreePoolTests {
    struct Rig {
        let f: ManagerFixture
        let project: Project
        var manager: SessionManager { f.manager }
        var repo: URL { f.repo }
    }

    /// A pooled fixture whose repo ignores `.build/` and `*.profraw` (committed); `repoConfig` is its `.percolator.json`.
    func rig(repoConfig: String? = nil) async throws -> Rig {
        let f = try await ManagerFixture.make(worktreeReuse: true)
        try GitFixture.write(".build/\n*.profraw\n", to: ".gitignore", in: f.repo)
        if let repoConfig { try GitFixture.write(repoConfig, to: ".percolator.json", in: f.repo) }
        try await GitFixture.commitAll("ignore", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        return Rig(f: f, project: project)
    }

    func create(_ r: Rig, _ name: String, workspace: WorkspaceRequest = .newWorktree(branch: nil, baseRef: nil)) async throws -> Session {
        try await r.manager.createSession(SessionCreateParams(projectID: r.project.id, name: name, workspace: workspace)).session
    }

    func archive(_ r: Rig, _ session: Session, force: Bool = false, removeWorktree: Bool = true) async throws -> Session {
        try await r.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: removeWorktree, force: force))
    }

    func path(_ session: Session) throws -> String {
        guard case let .worktree(path, _, _, _) = session.workspace else { throw CocoaError(.fileNoSuchFile) }
        return path
    }

    func url(_ session: Session) throws -> URL { URL(fileURLWithPath: try path(session), isDirectory: true) }

    func slots(_ r: Rig) async -> [WorktreePoolSlot] { await r.manager.poolSlots(r.project.id) }

    func exists(_ url: URL, _ name: String) -> Bool { FileManager.default.fileExists(atPath: url.appending(path: name).path) }

    // MARK: Create and recycle

    @Test func aNewWorktreeGetsTheFirstSlotHeld() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let session = try await create(r, "first")
        let slotPath = try path(session)
        #expect(URL(fileURLWithPath: slotPath).lastPathComponent == "ptr-01")
        guard case let .worktree(_, branch, _, owned) = session.workspace else { return }
        #expect(branch == "first" && owned)
        #expect(await slots(r) == [WorktreePoolSlot(path: slotPath, releasedAt: nil)])
        // Persisted.
        #expect(try WorktreePool.load(r.project.id, from: r.f.database) == [WorktreePoolSlot(path: slotPath, releasedAt: nil)])
        let second = try await create(r, "second")
        #expect(URL(fileURLWithPath: try path(second)).lastPathComponent == "ptr-02")
    }

    @Test func archiveThenCreateRecyclesTheSlotAtTheMainCheckoutsBase() async throws {
        let r = try await rig(repoConfig: #"{"worktrees": {"reuse": {"wipe": ["*.profraw"]}}}"#)
        defer { r.f.temp.remove() }
        let first = try await create(r, "first")
        let slot = try url(first)
        // In the slot, `HEAD` moves to a commit the next session must not start from.
        try GitFixture.write("slot only\n", to: "slot.txt", in: slot)
        try await GitFixture.commitAll("slot work", in: slot)
        try GitFixture.write("cache\n", to: ".build/keep", in: slot)
        try GitFixture.write("raw\n", to: "default.profraw", in: slot)
        try GitFixture.write("raw\n", to: ".build/deep.profraw", in: slot)
        let archived = try await archive(r, first)
        #expect(archived.status == .archived)
        #expect(FileManager.default.fileExists(atPath: slot.path))
        #expect(await slots(r) == [WorktreePoolSlot(path: slot.canonicalized.path, releasedAt: ManagerFixture.now)])
        // Left in the free slot meanwhile: untracked, so recycling removes it.
        try GitFixture.write("stray\n", to: "stray.txt", in: slot)
        // The main checkout moves on: the next session starts there.
        try GitFixture.write("main\n", to: "main.txt", in: r.repo)
        try await GitFixture.commitAll("main moves", in: r.repo)
        let mainHead = try await WorktreeService().headCommit(of: r.repo)

        let second = try await create(r, "second")
        #expect(try url(second).canonicalized.path == slot.canonicalized.path)
        guard case let .worktree(_, branch, baseRef, _) = second.workspace else { return }
        #expect(branch == "second" && baseRef == "HEAD")
        #expect(try await WorktreeService().currentBranch(worktree: slot) == "second")
        #expect(try await WorktreeService().headCommit(of: slot) == mainHead)
        #expect(exists(slot, ".build/keep"))
        #expect(!exists(slot, "default.profraw") && !exists(slot, ".build/deep.profraw"))
        #expect(!exists(slot, "stray.txt") && !exists(slot, "slot.txt") && exists(slot, "main.txt"))
        #expect(await slots(r) == [WorktreePoolSlot(path: slot.canonicalized.path, releasedAt: nil)])
        // The first session's unmerged branch is kept.
        #expect(try await WorktreeService().branchExists(repository: r.repo, branch: "first"))
    }

    @Test func anExistingBranchIsCheckedOutInAFreeSlot() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let first = try await create(r, "first")
        let slot = try url(first)
        _ = try await archive(r, first)
        try await GitFixture.git(["branch", "feature"], in: r.repo)
        let second = try await create(r, "", workspace: .existingBranch(name: "feature"))
        #expect(try url(second).canonicalized.path == slot.canonicalized.path)
        guard case let .worktree(_, branch, baseRef, owned) = second.workspace else { return }
        #expect(branch == "feature" && baseRef == nil && owned)
        #expect(try await WorktreeService().currentBranch(worktree: slot) == "feature")
    }

    @Test func anExistingBranchNameForANewWorktreeIsRefusedWithoutTouchingTheSlot() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let first = try await create(r, "first")
        _ = try await archive(r, first)
        let before = await slots(r)
        try await GitFixture.git(["branch", "taken"], in: r.repo)
        await #expect(throws: ProtocolError.self) { try await create(r, "x", workspace: .newWorktree(branch: "taken", baseRef: nil)) }
        #expect(await slots(r) == before)
    }

    @Test func aBaseThatDoesntResolveFailsAndGivesTheSlotBack() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let first = try await create(r, "first")
        _ = try await archive(r, first)
        let before = await slots(r)
        let error = await #expect(throws: ProtocolError.self) {
            try await create(r, "x", workspace: .newWorktree(branch: nil, baseRef: "no-such-ref"))
        }
        #expect(error?.code == .gitFailed)
        #expect(await slots(r) == before)
        #expect(await r.f.allSessions().allSatisfy { $0.status == .archived })
    }

    @Test func aSlotThatCantBeRecycledIsTrashedAndANewOneMade() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let first = try await create(r, "first")
        let broken = try url(first)
        _ = try await archive(r, first)
        // Not a worktree any more: every git step in it fails.
        try FileManager.default.removeItem(at: broken.appending(path: ".git"))
        let second = try await create(r, "second")
        let secondURL = try url(second)
        // The broken folder's name is skipped while its trashed copy waits for deletion: its cleanup deletes artifacts by path.
        #expect(secondURL.lastPathComponent == "ptr-02")
        #expect(!FileManager.default.fileExists(atPath: broken.path))
        #expect(try await WorktreeService().currentBranch(worktree: secondURL) == "second")
        #expect(await slots(r).map(\.path) == [secondURL.canonicalized.path])
        await r.manager.waitForWorktreeCleanups(r.project.id)
    }

    @Test func aRecycleFailingAfterItMadeTheBranchStillGetsANewSlotOnThatBranch() async throws {
        let r = try await rig(repoConfig: #"{"worktrees": {"reuse": {"wipe": ["*.profraw"]}}}"#)
        defer { r.f.temp.remove() }
        let first = try await create(r, "first")
        let slot = try url(first)
        _ = try await archive(r, first)
        // `switch -c second` succeeds; the wipe after it can't delete a file in a read-only folder.
        let locked = slot.appending(path: ".build/locked")
        try GitFixture.write("raw\n", to: ".build/locked/x.profraw", in: slot)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        let created: Result<Session, any Error>
        do { created = .success(try await create(r, "second")) } catch { created = .failure(error) }
        // The slot went to the trash (under the fixture's home) with the read-only folder: writable again, so it deletes.
        let all = FileManager.default.enumerator(at: r.f.temp.url, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        for folder in all where folder.lastPathComponent == "locked" {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        }
        await r.manager.waitForWorktreeCleanups(r.project.id)
        let second = try created.get()
        let secondURL = try url(second)
        #expect(secondURL.lastPathComponent == "ptr-02")
        #expect(try await WorktreeService().currentBranch(worktree: secondURL) == "second")
    }

    @Test func concurrentCreatesNeverShareASlot() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let first = try await create(r, "first")
        _ = try await archive(r, first)
        async let a = create(r, "a")
        async let b = create(r, "b")
        async let c = create(r, "c")
        let paths = try await [a, b, c].map { try path($0) }
        #expect(Set(paths).count == 3)
        #expect(paths.contains(try path(first)))
        #expect(await slots(r).allSatisfy { !$0.isFree })
    }

    @Test func aForkIntoANewWorktreeTakesASlotWithTheSourcesState() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let source = try await create(r, "source")
        let spare = try await create(r, "spare")
        let spareSlot = try url(spare)
        _ = try await archive(r, spare)
        try await r.f.installForkSource(source)
        let sourceURL = try url(source)
        try GitFixture.write("hello\nedited\n", to: "README.md", in: sourceURL)
        let fork = try await r.f.fork(source, workspace: .newWorktree(branch: "fork/try"), name: "try").session
        #expect(try url(fork).canonicalized.path == spareSlot.canonicalized.path)
        #expect(try String(contentsOf: spareSlot.appending(path: "README.md"), encoding: .utf8) == "hello\nedited\n")
        #expect(try await WorktreeService().currentBranch(worktree: spareSlot) == "fork/try")
    }

    @Test func aPreviewNeverReservesASlot() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let first = try await create(r, "first")
        _ = try await archive(r, first)
        let before = await slots(r)
        let preview = try await r.manager.previewWorkspace(SessionPreviewParams(projectID: r.project.id, name: "next", workspace: nil))
        #expect(preview.directoryName == "ptr-01" && preview.branch == "next")
        #expect(await slots(r) == before)
    }

    // MARK: Legacy `wt-NN` slots

    /// A free pooled slot under the name slots had before `ptr-NN`, as reconcile finds it.
    func legacySlot(_ r: Rig) async throws -> URL {
        let root = r.f.paths.worktreesRoot.appending(path: "snout", directoryHint: .isDirectory)
        let slot = root.appending(path: "wt-01", directoryHint: .isDirectory)
        try await GitFixture.git(["worktree", "add", "--detach", slot.path], in: r.repo)
        await r.manager.reconcileWorktreePools()
        return slot
    }

    @Test func aLegacySlotIsAdoptedAndRecycledWhereItIs() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let slot = try await legacySlot(r)
        #expect(await slots(r) == [WorktreePoolSlot(path: slot.canonicalized.path, releasedAt: ManagerFixture.now)])
        let first = try await create(r, "first")
        #expect(try url(first).canonicalized.path == slot.canonicalized.path)
        // Only a new folder gets the new name.
        let second = try await create(r, "second")
        #expect(try url(second).lastPathComponent == "ptr-01")
    }

    @Test func unarchiveAfterALegacySlotWasPrunedMakesANewSlot() async throws {
        let r = try await rig(repoConfig: #"{"worktrees": {"reuse": {"maxFree": 0}}}"#)
        defer { r.f.temp.remove() }
        let slot = try await legacySlot(r)
        let (session, used) = try await archivedWithWork(r)
        #expect(used.canonicalized.path == slot.canonicalized.path)
        #expect(!FileManager.default.fileExists(atPath: slot.path))
        let restored = try await unarchive(r, session)
        #expect(try url(restored).lastPathComponent == "ptr-01")
        #expect(try await WorktreeService().currentBranch(worktree: try url(restored)) == "wip")
    }

    // MARK: Release

    @Test func aMergedBranchIsDeletedAndTheSlotDetached() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let session = try await create(r, "done")
        let slot = try url(session)
        _ = try await archive(r, session)
        await r.manager.waitForWorktreeCleanups(r.project.id)
        #expect(try await !WorktreeService().branchExists(repository: r.repo, branch: "done"))
        #expect(try await WorktreeService().currentBranch(worktree: slot) == nil)
    }

    @Test func anUnmergedBranchNeverRefusesAndIsKept() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let session = try await create(r, "wip")
        let slot = try url(session)
        try GitFixture.write("work\n", to: "work.txt", in: slot)
        try await GitFixture.commitAll("work", in: slot)
        _ = try await archive(r, session)
        await r.manager.waitForWorktreeCleanups(r.project.id)
        #expect(try await WorktreeService().branchExists(repository: r.repo, branch: "wip"))
        #expect(try await WorktreeService().currentBranch(worktree: slot) == nil)
        #expect(await slots(r).first?.isFree == true)
    }

    @Test func aDirtySlotRefusesUntilForcedThenDiscardsAndReleases() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let session = try await create(r, "dirty")
        let slot = try url(session)
        try GitFixture.write("wip\n", to: "wip.txt", in: slot)
        let error = await #expect(throws: ProtocolError.self) { try await archive(r, session) }
        #expect(error?.code == .workspaceDirty)
        #expect(await slots(r).first?.isFree == false)
        _ = try await archive(r, session, force: true)
        #expect(!exists(slot, "wip.txt"))
        #expect(await slots(r).first?.isFree == true)
    }

    @Test func removeWorktreeFalseStillReleasesASlot() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let session = try await create(r, "keep")
        _ = try await archive(r, session, removeWorktree: false)
        #expect(await slots(r).first?.isFree == true)
    }

    @Test func aSlotAnotherLiveSessionWorksInStaysHeld() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let owner = try await create(r, "owner")
        let adopter = try await create(r, "adopter", workspace: .existingWorktree(path: try path(owner)))
        _ = try await archive(r, owner)
        #expect(await slots(r).first?.isFree == false)
        #expect(try await WorktreeService().currentBranch(worktree: try url(owner)) == "owner")
        // The adopter's archive doesn't own the slot either: still held by nobody's release, freed at the next start.
        _ = try await archive(r, adopter)
        #expect(FileManager.default.fileExists(atPath: try path(owner)))
    }

    @Test func aSlotThatCantBeDetachedIsTrashedInstead() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let session = try await create(r, "broken")
        let slot = try url(session)
        try FileManager.default.removeItem(at: slot.appending(path: ".git"))
        _ = try await archive(r, session, force: true)
        #expect(!FileManager.default.fileExists(atPath: slot.path))
        #expect(await slots(r).isEmpty)
        await r.manager.waitForWorktreeCleanups(r.project.id)
    }

    // MARK: Unarchive (#749)

    func unarchive(_ r: Rig, _ session: Session) async throws -> Session {
        try await r.manager.unarchiveSession(SessionTarget(sessionID: session.id))
    }

    /// A session "wip" with one commit of its own, archived (its unmerged branch kept, the slot freed).
    func archivedWithWork(_ r: Rig) async throws -> (session: Session, slot: URL) {
        let session = try await create(r, "wip")
        let slot = try url(session)
        try GitFixture.write("work\n", to: "work.txt", in: slot)
        try await GitFixture.commitAll("work", in: slot)
        _ = try await archive(r, session)
        await r.manager.waitForWorktreeCleanups(r.project.id)
        return (session, slot)
    }

    @Test func unarchiveChecksTheKeptBranchOutAgainInItsFreeSlot() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let (session, slot) = try await archivedWithWork(r)
        let restored = try await unarchive(r, session)
        #expect(restored.status == .idle)
        #expect(try url(restored).canonicalized.path == slot.canonicalized.path)
        guard case let .worktree(_, branch, baseRef, owned) = restored.workspace else { return }
        #expect(branch == "wip" && baseRef == "HEAD" && owned)
        #expect(try await WorktreeService().currentBranch(worktree: slot) == "wip")
        #expect(exists(slot, "work.txt"))
        #expect(await slots(r) == [WorktreePoolSlot(path: slot.canonicalized.path, releasedAt: nil)])
        // Stored, not only published.
        await r.f.store.flush()
        #expect(await r.f.store.session(session.id)?.workspace == restored.workspace)
    }

    @Test func unarchiveAfterTheSlotWasReusedTakesAnotherSlot() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let (session, slot) = try await archivedWithWork(r)
        let taker = try await create(r, "taker")
        #expect(try url(taker).canonicalized.path == slot.canonicalized.path)
        let restored = try await unarchive(r, session)
        let other = try url(restored)
        #expect(other.lastPathComponent == "ptr-02")
        #expect(try await WorktreeService().currentBranch(worktree: other) == "wip")
        #expect(exists(other, "work.txt"))
        // The taker's slot is untouched.
        #expect(try await WorktreeService().currentBranch(worktree: slot) == "taker")
        let held = await slots(r)
        #expect(held.count == 2 && held.allSatisfy { !$0.isFree })
    }

    @Test func unarchiveOfADeletedMergedBranchStartsItAgainAtTheBase() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let session = try await create(r, "done")
        _ = try await archive(r, session)
        await r.manager.waitForWorktreeCleanups(r.project.id)
        #expect(try await !WorktreeService().branchExists(repository: r.repo, branch: "done"))
        try GitFixture.write("main\n", to: "main.txt", in: r.repo)
        try await GitFixture.commitAll("main moves", in: r.repo)
        let mainHead = try await WorktreeService().headCommit(of: r.repo)
        let restored = try await unarchive(r, session)
        #expect(restored.status == .idle && restored.name == "done")
        let slot = try url(restored)
        guard case let .worktree(_, branch, baseRef, owned) = restored.workspace else { return }
        #expect(branch == "done" && baseRef == "HEAD" && owned)
        #expect(try await WorktreeService().currentBranch(worktree: slot) == "done")
        #expect(try await WorktreeService().headCommit(of: slot) == mainHead)
    }

    @Test func unarchiveAfterTheSlotWasPrunedMakesANewSlot() async throws {
        let r = try await rig(repoConfig: #"{"worktrees": {"reuse": {"maxFree": 0}}}"#)
        defer { r.f.temp.remove() }
        let (session, slot) = try await archivedWithWork(r)
        #expect(!FileManager.default.fileExists(atPath: slot.path))
        #expect(await slots(r).isEmpty)
        let restored = try await unarchive(r, session)
        let fresh = try url(restored)
        #expect(fresh.lastPathComponent == "ptr-02", "the pruned slot's path is retired this run")
        #expect(try await WorktreeService().currentBranch(worktree: fresh) == "wip")
        #expect(exists(fresh, "work.txt"))
    }

    @Test func unarchiveWhenTheBranchIsCheckedOutElsewhereIsWorktreeMissingAndLeavesNothing() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let (session, slot) = try await archivedWithWork(r)
        _ = try await create(r, "", workspace: .existingBranch(name: "wip"))
        let before = await slots(r)
        let error = await #expect(throws: ProtocolError.self) { try await unarchive(r, session) }
        #expect(error?.code == .worktreeMissing)
        #expect(await r.f.store.session(session.id)?.status == .archived)
        #expect(await slots(r) == before)
        #expect(!FileManager.default.fileExists(atPath: slot.deletingLastPathComponent().appending(path: "ptr-02").path))
    }

    @Test func aFailedSaveGivesTheSlotBackAndDeletesTheBranchItMade() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let session = try await create(r, "done")
        _ = try await archive(r, session)
        await r.manager.waitForWorktreeCleanups(r.project.id)
        let taker = try await create(r, "taker")
        try StateRows.failWrites(r.f.paths, of: "session")
        await #expect(throws: ProtocolError.self) { try await unarchive(r, session) }
        try StateRows.allowWrites(r.f.paths, of: "session")
        #expect(await r.f.store.session(session.id)?.status == .archived)
        #expect(try await !WorktreeService().branchExists(repository: r.repo, branch: "done"))
        let free = await slots(r).filter(\.isFree)
        let takerPath = try path(taker)
        #expect(free.count == 1 && free.first?.path != takerPath)
        if let made = free.first {
            #expect(try await WorktreeService().currentBranch(worktree: URL(fileURLWithPath: made.path)) == nil)
        }
    }

    @Test func aFailedSaveKeepsAnExistingBranch() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let (session, _) = try await archivedWithWork(r)
        try StateRows.failWrites(r.f.paths, of: "session")
        await #expect(throws: ProtocolError.self) { try await unarchive(r, session) }
        try StateRows.allowWrites(r.f.paths, of: "session")
        #expect(try await WorktreeService().branchExists(repository: r.repo, branch: "wip"))
        #expect(await slots(r).first?.isFree == true)
    }

    @Test func aRestoreIntoAnotherSlotTakesTheAgentsTranscriptAlong() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let conversation = "00000000-0000-4000-8000-0000000000aa"
        let created = try await create(r, "wip")
        let session = try await r.f.store.updateSession(created.id) { $0.agents[0].conversationID = conversation }
        let slot = try url(session)
        let projects = r.f.claudeHome.appending(path: "projects", directoryHint: .isDirectory)
        let old = projects.appending(path: ClaudeTranscripts.folderName(forWorkspace: slot), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("history\n".utf8).write(to: old.appending(path: "\(conversation).jsonl"))
        try GitFixture.write("work\n", to: "work.txt", in: slot)
        try await GitFixture.commitAll("work", in: slot)
        _ = try await archive(r, session)
        _ = try await create(r, "taker")
        let restored = try await unarchive(r, session)
        let moved = projects.appending(path: ClaudeTranscripts.folderName(forWorkspace: try url(restored)), directoryHint: .isDirectory)
        #expect(try String(contentsOf: moved.appending(path: "\(conversation).jsonl"), encoding: .utf8) == "history\n")
    }

    @Test func aDeletedBranchThatWasThePersonsIsNeverMadeAgain() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        try await GitFixture.git(["branch", "mine"], in: r.repo)
        let session = try await create(r, "", workspace: .existingBranch(name: "mine"))
        _ = try await archive(r, session)
        await r.manager.waitForWorktreeCleanups(r.project.id)
        try await GitFixture.git(["branch", "-D", "mine"], in: r.repo)
        let error = await #expect(throws: ProtocolError.self) { try await unarchive(r, session) }
        #expect(error?.code == .worktreeMissing)
        #expect(try await !WorktreeService().branchExists(repository: r.repo, branch: "mine"))
        #expect(await slots(r).allSatisfy(\.isFree))
    }

    @Test func withReuseOffADeletedBranchComesBackBesideAFolderOfItsName() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let session = try await create(r, "done")
        let root = try url(session).deletingLastPathComponent()
        _ = try await archive(r, session)
        await r.manager.waitForWorktreeCleanups(r.project.id)
        try ManagerFixture.writeConfig(paths: r.f.paths, fake: r.f.fake, claudeHome: r.f.claudeHome, worktreeReuse: false)
        try FileManager.default.createDirectory(at: root.appending(path: "done"), withIntermediateDirectories: true)
        let restored = try await unarchive(r, session)
        #expect(try url(restored).lastPathComponent == "done-2")
        #expect(try await WorktreeService().currentBranch(worktree: try url(restored)) == "done")
    }

    @Test func withReuseOffAFailedSaveRemovesTheFolderItMade() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let (session, slot) = try await archivedWithWork(r)
        try ManagerFixture.writeConfig(paths: r.f.paths, fake: r.f.fake, claudeHome: r.f.claudeHome, worktreeReuse: false)
        let manager = FileManager.default
        try StateRows.failWrites(r.f.paths, of: "session")
        await #expect(throws: ProtocolError.self) { try await unarchive(r, session) }
        try StateRows.allowWrites(r.f.paths, of: "session")
        #expect(!manager.fileExists(atPath: slot.deletingLastPathComponent().appending(path: "wip").path))
        #expect(try await WorktreeService().branchExists(repository: r.repo, branch: "wip"))
        #expect(await r.f.store.session(session.id)?.status == .archived)
    }

    @Test func withReuseOffAReleasedSessionComesBackInItsOwnFolder() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let (session, _) = try await archivedWithWork(r)
        try ManagerFixture.writeConfig(paths: r.f.paths, fake: r.f.fake, claudeHome: r.f.claudeHome, worktreeReuse: false)
        let restored = try await unarchive(r, session)
        let folder = try url(restored)
        #expect(folder.lastPathComponent == "wip")
        #expect(try await WorktreeService().currentBranch(worktree: folder) == "wip")
        #expect(exists(folder, "work.txt"))
    }

    @Test func withReuseOffASlotSessionIsTrashedAndLeavesThePool() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let session = try await create(r, "slot")
        let slot = try url(session)
        try ManagerFixture.writeConfig(paths: r.f.paths, fake: r.f.fake, claudeHome: r.f.claudeHome, worktreeReuse: false)
        _ = try await archive(r, session)
        #expect(!FileManager.default.fileExists(atPath: slot.path))
        #expect(await slots(r).isEmpty)
        // And a new session gets a per-session folder again.
        let legacy = try await create(r, "legacy")
        #expect(URL(fileURLWithPath: try path(legacy)).lastPathComponent == "legacy")
        await r.manager.waitForWorktreeCleanups(r.project.id)
    }

    // MARK: Prune

    @Test func freeSlotsOverTheCapArePrunedLeastRecentFirst() async throws {
        let r = try await rig(repoConfig: #"{"worktrees": {"reuse": {"maxFree": 1}}}"#)
        defer { r.f.temp.remove() }
        let a = try await create(r, "a")
        let b = try await create(r, "b")
        _ = try await archive(r, a)
        // Released later: the one to keep.
        await r.manager.setPoolSlots(r.manager.poolSlots(r.project.id).map {
            $0.isFree ? WorktreePoolSlot(path: $0.path, releasedAt: ManagerFixture.now.addingTimeInterval(-60)) : $0
        }, for: r.project.id)
        _ = try await archive(r, b)
        #expect(await slots(r).map(\.path) == [try url(b).canonicalized.path])
        #expect(!FileManager.default.fileExists(atPath: try path(a)))
        await r.manager.waitForWorktreeCleanups(r.project.id)
        // Its branch was merged and deleted; the trashed folder is gone.
        #expect((try? FileManager.default.contentsOfDirectory(atPath: r.f.paths.worktreeTrashRoot.path))?.isEmpty ?? true)
    }

    @Test func idleSlotsArePrunedAndRecentOnesKept() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let old = try await create(r, "old")
        let recent = try await create(r, "recent")
        _ = try await archive(r, old)
        _ = try await archive(r, recent)
        let oldPath = try url(old).canonicalized.path
        await r.manager.setPoolSlots(r.manager.poolSlots(r.project.id).map {
            $0.path == oldPath ? WorktreePoolSlot(path: $0.path, releasedAt: ManagerFixture.now.addingTimeInterval(-8 * 86_400)) : $0
        }, for: r.project.id)
        await r.manager.pruneWorktreePools()
        #expect(await slots(r).map(\.path) == [try url(recent).canonicalized.path])
        #expect(!FileManager.default.fileExists(atPath: oldPath))
        await r.manager.waitForWorktreeCleanups(r.project.id)
    }

    @Test func maintenancePrunesDailyUntilCancelled() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let old = try await create(r, "old")
        _ = try await archive(r, old)
        let oldPath = try url(old).canonicalized.path
        await r.manager.setPoolSlots([WorktreePoolSlot(path: oldPath, releasedAt: .distantPast)], for: r.project.id)
        let clock = ManualClock()
        let manager = r.manager
        let task = Task { await manager.runPoolMaintenance(clock: clock) }
        // One prune at once (startup), then the daily sleep.
        await clock.waitForSleepers(1)
        #expect(await slots(r).isEmpty)
        let later = try await create(r, "later")
        _ = try await archive(r, later)
        let laterPath = try url(later).canonicalized.path
        await r.manager.setPoolSlots([WorktreePoolSlot(path: laterPath, releasedAt: .distantPast)], for: r.project.id)
        clock.advance(by: SessionManager.poolMaintenanceInterval)
        await clock.waitForSleepers(1)
        #expect(await slots(r).isEmpty)
        task.cancel()
        await task.value
        await r.manager.waitForWorktreeCleanups(r.project.id)
    }

    // MARK: Reconcile

    @Test func reconcileDropsMissingFoldersAdoptsUnknownSlotsAndFreesStaleHolds() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let held = try await create(r, "held")
        let gone = try await create(r, "gone")
        let stale = try await create(r, "stale")
        let goneURL = try url(gone)
        // Folder removed outside Percolator; session record archived by hand so it isn't live.
        try FileManager.default.removeItem(at: goneURL)
        _ = try await r.f.store.updateSession(gone.id) { $0.status = .archived }
        // Archived without the pool knowing (an older daemon): its slot is still marked held.
        _ = try await r.f.store.updateSession(stale.id) { $0.status = .archived }
        // A registered `ptr-NN` the pool never heard of (its file was lost).
        let root = goneURL.deletingLastPathComponent()
        let unknown = root.appending(path: "ptr-07", directoryHint: .isDirectory)
        try await GitFixture.git(["worktree", "add", "--detach", unknown.path], in: r.repo)
        // A registered worktree with another name is never adopted.
        let other = root.appending(path: "custom", directoryHint: .isDirectory)
        try await GitFixture.git(["worktree", "add", "--detach", other.path], in: r.repo)

        await r.manager.reconcileWorktreePools()
        let byName = Dictionary(uniqueKeysWithValues: await slots(r).map { ($0.name, $0) })
        #expect(Set(byName.keys) == ["ptr-01", "ptr-03", "ptr-07"])
        #expect(byName["ptr-01"]?.isFree == false)
        #expect(byName["ptr-03"]?.releasedAt == ManagerFixture.now)
        #expect(byName["ptr-07"]?.releasedAt == ManagerFixture.now)
        #expect(try path(held).hasSuffix("ptr-01"))
        // Git forgot the removed folder, so its name can be a slot again.
        let listed = try await WorktreeService().list(repository: r.repo).map { URL(fileURLWithPath: $0.path).lastPathComponent }
        #expect(!listed.contains("ptr-02"))
    }

    @Test func reconcileDropsAPoolFolderGitNoLongerListsButLeavesItAlone() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let session = try await create(r, "lost")
        let slot = try url(session)
        // A live session's folder git forgot (re-cloned repo, pruned registration): its files are someone's work.
        try await GitFixture.git(["worktree", "remove", "--force", slot.path], in: r.repo)
        try GitFixture.write("work\n", to: "work.txt", in: slot)
        await r.manager.reconcileWorktreePools()
        #expect(await slots(r).isEmpty)
        #expect(exists(slot, "work.txt"))
        // Never a new slot's folder either.
        let next = try await create(r, "next")
        #expect(try url(next).lastPathComponent == "ptr-02")
    }

    @Test func reconcileNeverFreesADirtySlotNobodyLiveHolds() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let session = try await create(r, "kept")
        let slot = try url(session)
        try GitFixture.write("wip\n", to: "wip.txt", in: slot)
        // Archived without a release (an older daemon, or an adopter that left it): still held, with uncommitted work.
        _ = try await r.f.store.updateSession(session.id) { $0.status = .archived }
        // An unknown dirty `ptr-NN` isn't adopted either.
        let unknown = slot.deletingLastPathComponent().appending(path: "ptr-05", directoryHint: .isDirectory)
        try await GitFixture.git(["worktree", "add", "--detach", unknown.path], in: r.repo)
        try GitFixture.write("wip\n", to: "wip.txt", in: unknown)
        await r.manager.reconcileWorktreePools()
        #expect(await slots(r).isEmpty)
        #expect(exists(slot, "wip.txt") && exists(unknown, "wip.txt"))
        // Out of the pool, it is the session's folder again: unarchive brings it back.
        let restored = try await r.manager.unarchiveSession(SessionTarget(sessionID: session.id))
        #expect(restored.status == .idle)
    }

    @Test func aRestartedManagerReadsThePoolBackAndAgreesWithGit() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let session = try await create(r, "one")
        _ = try await archive(r, session)
        let expected = await slots(r)
        // A fresh manager over the same home: the pool comes from the database.
        let manager = SessionManager(
            store: r.f.store, worktrees: WorktreeService(), configLoader: ConfigLoader(paths: r.f.paths), agents: r.f.agents,
            terminals: r.f.terminals, accounts: r.f.accounts, paths: r.f.paths, database: r.f.database, hostID: ManagerFixture.host,
            now: { ManagerFixture.now }
        )
        await manager.reconcileWorktreePools()
        #expect(await manager.poolSlots(r.project.id) == expected)
    }

    // MARK: Edge paths

    @Test func anInvalidTypedBranchIsRefusedBeforeAnySlotIsTaken() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let error = await #expect(throws: ProtocolError.self) { try await create(r, "x", workspace: .newWorktree(branch: "bad..name", baseRef: nil)) }
        #expect(error?.code == .invalidBranchName)
        #expect(await slots(r).isEmpty)
    }

    @Test func aDerivedBranchThatExistsGetsASuffix() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        try await GitFixture.git(["branch", "dup"], in: r.repo)
        let session = try await create(r, "dup")
        guard case let .worktree(_, branch, _, _) = session.workspace else { return }
        #expect(branch == "dup-2")
    }

    @Test func aWriteThatTurnsDirtyAfterTheStopRefusesTheRelease() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let session = try await create(r, "late")
        let slot = try url(session)
        await r.manager.setAfterStopForTesting { try? GitFixture.write("late\n", to: "late.txt", in: slot) }
        let error = await #expect(throws: ProtocolError.self) { try await archive(r, session) }
        #expect(error?.code == .workspaceDirty)
        #expect(await slots(r).first?.isFree == false)
    }

    @Test func anUnwritablePoolTableKeepsThePoolInMemory() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        try r.f.database.blockWrites(to: .worktreeSlot)
        let session = try await create(r, "one")
        #expect(await slots(r).map(\.path) == [try url(session).canonicalized.path])
        #expect(try storedRows(r.f.database, .worktreeSlot).isEmpty)
    }

    @Test func aBranchCheckedOutBeforeAFreshSlotsCheckoutFailsAndLeavesNoSlot() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        try await GitFixture.git(["branch", "feature"], in: r.repo)
        let repo = r.repo
        await r.manager.setBeforeWorktreeAddForTesting { _ in _ = try? await GitFixture.git(["switch", "feature"], in: repo) }
        let error = await #expect(throws: ProtocolError.self) { try await create(r, "", workspace: .existingBranch(name: "feature")) }
        #expect(error?.code == .branchCheckedOut)
        #expect(await slots(r).isEmpty)
        let root = r.f.paths.worktreesRoot.appending(path: "snout", directoryHint: .isDirectory)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "ptr-01").path))
    }

    @Test func aBranchCheckedOutBeforeARecycleGivesTheSlotBack() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let first = try await create(r, "first")
        _ = try await archive(r, first)
        let before = await slots(r)
        try await GitFixture.git(["branch", "feature"], in: r.repo)
        let repo = r.repo
        await r.manager.setBeforeWorktreeAddForTesting { _ in _ = try? await GitFixture.git(["switch", "feature"], in: repo) }
        let error = await #expect(throws: ProtocolError.self) { try await create(r, "", workspace: .existingBranch(name: "feature")) }
        #expect(error?.code == .branchCheckedOut)
        #expect(await slots(r) == before)
        #expect(FileManager.default.fileExists(atPath: try path(first)))
    }

    @Test func checkoutErrorsMapByKind() {
        let held = GitError(arguments: ["worktree", "add"], status: 128, stderr: "fatal: 'b' is already checked out at '/x'")
        #expect(SessionManager.checkoutError(held, branch: "b").code == .branchCheckedOut)
        #expect(SessionManager.checkoutError(held, branch: nil).code == .gitFailed)
        #expect(SessionManager.checkoutError(CocoaError(.fileWriteNoPermission), branch: nil).code == .gitFailed)
        let refusal = ProtocolError(code: .branchExists, message: "x")
        #expect(SessionManager.checkoutError(refusal, branch: nil).code == .branchExists)
    }

    @Test func pruningAFreeSlotWhoseFolderIsGoneDropsIt() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let session = try await create(r, "gone")
        _ = try await archive(r, session)
        try FileManager.default.removeItem(at: try url(session))
        await r.manager.setPoolSlots(await slots(r).map { WorktreePoolSlot(path: $0.path, releasedAt: .distantPast) }, for: r.project.id)
        await r.manager.pruneWorktreePools()
        #expect(await slots(r).isEmpty)
        await r.manager.waitForWorktreeCleanups(r.project.id)
    }

    @Test func aLockedSlotIsNeverPruned() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let session = try await create(r, "locked")
        _ = try await archive(r, session)
        try await GitFixture.git(["worktree", "lock", try path(session)], in: r.repo)
        await r.manager.setPoolSlots(await slots(r).map { WorktreePoolSlot(path: $0.path, releasedAt: .distantPast) }, for: r.project.id)
        await r.manager.pruneWorktreePools()
        #expect(await slots(r).count == 1)
        #expect(FileManager.default.fileExists(atPath: try path(session)))
    }

    @Test func aSlotThatCantBeMovedToTheTrashIsRemovedInPlace() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let session = try await create(r, "pinned")
        _ = try await archive(r, session)
        await r.manager.setWorktreeTrashForTesting(WorktreeTrash(root: r.f.paths.worktreeTrashRoot, move: { _, _ in throw POSIXError(.EXDEV) }))
        await r.manager.setPoolSlots(await slots(r).map { WorktreePoolSlot(path: $0.path, releasedAt: .distantPast) }, for: r.project.id)
        await r.manager.pruneWorktreePools()
        #expect(await slots(r).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: try path(session)))
        // Unregistered already: a second removal attempt fails and is only logged.
        try FileManager.default.createDirectory(at: try url(session), withIntermediateDirectories: true)
        await r.manager.trashSlot(WorktreePoolSlot(path: try url(session).canonicalized.path, releasedAt: nil), project: r.project, reason: "Test")
        #expect(FileManager.default.fileExists(atPath: try path(session)))
    }

    @Test func pruningSkipsASlotACreateReservedMeanwhile() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let session = try await create(r, "taken")
        // The prune's list said free; the pool now says held.
        let slot = WorktreePoolSlot(path: try url(session).canonicalized.path, releasedAt: .distantPast)
        #expect(await !r.manager.trashSlot(slot, project: r.project, reason: "Test", onlyIfFree: true))
        #expect(await slots(r).count == 1)
        #expect(FileManager.default.fileExists(atPath: slot.path))
        // Gone from the pool entirely: nothing to do either.
        await r.manager.setPoolSlots([], for: r.project.id)
        #expect(await !r.manager.trashSlot(slot, project: r.project, reason: "Test", onlyIfFree: true))
        #expect(FileManager.default.fileExists(atPath: slot.path))
    }

    @Test func aLockedFreeSlotIsNeverPicked() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let first = try await create(r, "first")
        _ = try await archive(r, first)
        try await GitFixture.git(["worktree", "lock", try path(first)], in: r.repo)
        let second = try await create(r, "second")
        #expect(try url(second).lastPathComponent == "ptr-02")
        #expect(await slots(r).first { $0.path == (try? url(first).canonicalized.path) }?.isFree == true)
    }

    @Test func aSlotLockedAfterItWasPickedIsGivenBackFreeWhenItsRecycleFails() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let first = try await create(r, "first")
        let slot = try url(first)
        _ = try await archive(r, first)
        let repo = r.repo
        await r.manager.setBeforeWorktreeAddForTesting { directory in
            guard directory.canonicalized.path == slot.canonicalized.path else { return }
            _ = try? await GitFixture.git(["worktree", "lock", slot.path], in: repo)
            try? FileManager.default.removeItem(at: slot.appending(path: ".git"))
        }
        let second = try await create(r, "second")
        #expect(try url(second).lastPathComponent == "ptr-02")
        #expect(await slots(r).first { $0.path == slot.canonicalized.path }?.isFree == true)
        #expect(FileManager.default.fileExists(atPath: slot.path))
    }

    @Test func withReuseOffAKeptSlotLeavesThePoolAtArchive() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let session = try await create(r, "kept")
        let slot = try url(session)
        try ManagerFixture.writeConfig(paths: r.f.paths, fake: r.f.fake, claudeHome: r.f.claudeHome, worktreeReuse: false)
        _ = try await archive(r, session, removeWorktree: false)
        #expect(await slots(r).isEmpty)
        #expect(FileManager.default.fileExists(atPath: slot.path))
        _ = try await r.manager.unarchiveSession(SessionTarget(sessionID: session.id))
    }

    @Test func unarchiveIsRefusedWhenANewSessionRecycledTheSlotOntoTheSameBranch() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let first = try await create(r, "feat")
        let slot = try url(first)
        try GitFixture.write("work\n", to: "work.txt", in: slot)
        try await GitFixture.commitAll("work", in: slot)
        _ = try await archive(r, first)
        let second = try await create(r, "", workspace: .existingBranch(name: "feat"))
        #expect(try url(second).canonicalized.path == slot.canonicalized.path)
        let error = await #expect(throws: ProtocolError.self) { try await r.manager.unarchiveSession(SessionTarget(sessionID: first.id)) }
        #expect(error?.code == .worktreeMissing)
    }

    @Test func aSlotTheOwnerLeftToAnAdopterIsRemovedWithTheProject() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let owner = try await create(r, "owner")
        let slot = try url(owner)
        _ = try await create(r, "adopter", workspace: .existingWorktree(path: slot.path))
        _ = try await archive(r, owner)
        // The archived owner still has the slot (never released): removal handles it like any owned worktree.
        #expect(try await !r.manager.slotReleased(by: #require(await r.f.store.session(owner.id))))
        _ = try await r.manager.removeProject(r.project.id, removeWorktrees: true, force: true)
        #expect(!FileManager.default.fileExists(atPath: slot.path))
        await r.manager.waitForWorktreeCleanups(r.project.id)
    }

    @Test func aSlotRemovedWithItsProjectIsNeverANewSlotsFolderThisRun() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let session = try await create(r, "live")
        let slot = try url(session)
        _ = try await r.manager.removeProject(r.project.id, removeWorktrees: true, force: true)
        await r.manager.waitForWorktreeCleanups(r.project.id)
        #expect(!FileManager.default.fileExists(atPath: slot.path))
        let again = try await r.manager.addProject(path: r.repo.path)
        let next = try await r.manager.createSession(SessionCreateParams(projectID: again.id, name: "next", workspace: .newWorktree(branch: nil, baseRef: nil))).session
        #expect(try url(next).canonicalized.path != slot.canonicalized.path)
    }

    @Test func aPooledForkIgnoresLegacyFoldersNamedLikeIt() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let source = try await create(r, "source")
        try await r.f.installForkSource(source)
        await r.manager.setMaxBranchSuffixForTesting(1)
        let root = try url(source).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: root.appending(path: "try"), withIntermediateDirectories: true)
        let fork = try await r.f.fork(source, workspace: .newWorktree(branch: "fork/try"), name: "try").session
        #expect(try url(fork).lastPathComponent == "ptr-02")
    }

    // MARK: Project removal

    @Test func removingAProjectTrashesItsFreeSlots() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let session = try await create(r, "one")
        let slot = try url(session)
        _ = try await archive(r, session)
        _ = try await r.manager.removeProject(r.project.id, removeWorktrees: false, force: false)
        #expect(!FileManager.default.fileExists(atPath: slot.path))
        await r.manager.waitForWorktreeCleanups(r.project.id)
    }
}

/// `worktreeSlot` rows (#748): tolerant of hostile and newer content.
@Suite(.timeLimit(.minutes(1))) struct WorktreePoolRowTests {
    static let project = ProjectID(host: HostID(rawValue: "test"), local: "p1")
    static let other = ProjectID(host: HostID(rawValue: "test"), local: "p2")

    func withDatabase(_ body: (DaemonDatabase) throws -> Void) throws {
        let temp = try TempDir()
        defer { temp.remove() }
        try body(try testDatabase(in: temp.url))
    }

    func seed(_ database: DaemonDatabase, id: String, _ json: String) throws {
        try seedRow(database, .worktreeSlot, owner: Self.project.local, id: id, json)
    }

    @Test func roundTrips() throws {
        try withDatabase { database in
            let slots = [WorktreePoolSlot(path: "/w/ptr-01", releasedAt: nil), WorktreePoolSlot(path: "/w/ptr-02", releasedAt: Date(timeIntervalSince1970: 1_000))]
            try WorktreePool.save(slots, for: Self.project, to: database)
            #expect(try WorktreePool.load(Self.project, from: database) == slots)
        }
    }

    @Test func savingReplacesOnlyThatProjectsRows() throws {
        try withDatabase { database in
            let kept = [WorktreePoolSlot(path: "/o/ptr-01", releasedAt: nil)]
            try WorktreePool.save(kept, for: Self.other, to: database)
            try WorktreePool.save([WorktreePoolSlot(path: "/w/ptr-01", releasedAt: nil)], for: Self.project, to: database)
            try WorktreePool.save([WorktreePoolSlot(path: "/w/ptr-02", releasedAt: nil)], for: Self.project, to: database)
            #expect(try WorktreePool.load(Self.project, from: database).map(\.path) == ["/w/ptr-02"])
            #expect(try WorktreePool.load(Self.other, from: database) == kept)
            try WorktreePool.save([], for: Self.project, to: database)
            #expect(try WorktreePool.load(Self.project, from: database).isEmpty)
            #expect(try WorktreePool.load(Self.other, from: database) == kept)
        }
    }

    @Test func aMalformedSlotIsDroppedAlone() throws {
        try withDatabase { database in
            try seed(database, id: "/w/ptr-01", #"{"path": "/w/ptr-01"}"#)
            try seed(database, id: "/w/number", #"{"path": 3}"#)
            try seed(database, id: "/w/nope", #"{"nope": true}"#)
            try seed(database, id: "/w/json", "not json")
            try seed(database, id: "relative", #"{"path": "relative"}"#)
            try seed(database, id: "/w/ptr-02", #"{"path": "/w/ptr-02", "releasedAt": "not a date"}"#)
            // The path must be the row's id.
            try seed(database, id: "/w/mismatch", #"{"path": "/w/ptr-04"}"#)
            try seed(database, id: "/w/ptr-03", #"{"path": "/w/ptr-03", "releasedAt": "2026-01-01T00:00:00Z"}"#)
            let slots = try WorktreePool.load(Self.project, from: database)
            #expect(slots.map(\.path) == ["/w/ptr-01", "/w/ptr-03"])
            #expect(slots.first?.releasedAt == nil)
        }
    }

    @Test func unknownFieldsAreIgnored() throws {
        try withDatabase { database in
            try seed(database, id: "/w/ptr-01", #"{"path": "/w/ptr-01", "releasedAt": "2026-01-01T00:00:00Z", "extra": 1}"#)
            #expect(try WorktreePool.load(Self.project, from: database).map(\.path) == ["/w/ptr-01"])
        }
    }

    @Test func aMissingDatabaseReadsEmptyAndRefusesWritesAndAnUnreadableOneThrows() throws {
        #expect(try WorktreePool.load(Self.project, from: nil).isEmpty)
        #expect(throws: ProtocolError.self) { try WorktreePool.save([], for: Self.project, to: nil) }
        try withDatabase { database in
            #expect(try WorktreePool.load(Self.project, from: database).isEmpty)
            try database.dropTable(.worktreeSlot)
            #expect(throws: (any Error).self) { try WorktreePool.load(Self.project, from: database) }
        }
    }

    @Test func aPoolThatCouldntBeReadNeverReplacesItsRows() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let stored = [WorktreePoolSlot(path: "/w/ptr-01", releasedAt: nil)]
        try WorktreePool.save(stored, for: Self.project, to: f.database)
        try f.database.hideTable(.worktreeSlot)
        #expect(await f.manager.poolSlots(Self.project).isEmpty)
        try f.database.unhideTable(.worktreeSlot)
        let reserved = [WorktreePoolSlot(path: "/w/ptr-02", releasedAt: nil)]
        await f.manager.setPoolSlots(reserved, for: Self.project)
        #expect(await f.manager.poolSlots(Self.project) == reserved, "held for the run")
        #expect(try WorktreePool.load(Self.project, from: f.database) == stored)
    }

    @Test func slotNames() {
        #expect(WorktreePool.slotName(1) == "ptr-01" && WorktreePool.slotName(123) == "ptr-123")
        #expect(WorktreePool.isSlotName("ptr-01") && WorktreePool.isSlotName("ptr-100"))
        #expect(!WorktreePool.isSlotName("ptr-1") && !WorktreePool.isSlotName("ptr-ab") && !WorktreePool.isSlotName("743-issue"))
        #expect(!WorktreePool.isSlotName("ptr-٠١"))
        // Slots made before `ptr-NN` stay slots.
        #expect(WorktreePool.isSlotName("wt-01") && WorktreePool.isSlotName("wt-100"))
        #expect(!WorktreePool.isSlotName("wt-1") && !WorktreePool.isSlotName("wt-ab") && !WorktreePool.isSlotName("ptrwt-01"))
    }
}
