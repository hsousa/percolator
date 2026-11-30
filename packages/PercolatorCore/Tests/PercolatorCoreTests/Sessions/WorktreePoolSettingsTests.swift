import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore
@_spi(Testing) import PercolatorStore

/// #750: the worktree pool's settings keys (`project.updateSetting`), the cap following them, `project.emptyWorktreePool`
/// and the counts on `Project.worktreePool`.
@Suite(.timeLimit(.minutes(1))) struct WorktreePoolSettingsTests {
    struct Rig {
        let f: ManagerFixture
        let project: Project
        var manager: SessionManager { f.manager }
    }

    func rig(repoConfig: String? = nil) async throws -> Rig {
        let f = try await ManagerFixture.make(worktreeReuse: true)
        if let repoConfig { try GitFixture.write(repoConfig, to: ".percolator.json", in: f.repo) }
        try GitFixture.write(".percolator.local.json\n", to: ".gitignore", in: f.repo)
        try await GitFixture.commitAll("setup", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        return Rig(f: f, project: project)
    }

    func create(_ r: Rig, _ name: String) async throws -> Session {
        try await r.manager.createSession(
            SessionCreateParams(projectID: r.project.id, name: name, workspace: .newWorktree(branch: nil, baseRef: nil))).session
    }

    func archive(_ r: Rig, _ session: Session) async throws {
        _ = try await r.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
    }

    func path(_ session: Session) throws -> String {
        guard case let .worktree(path, _, _, _) = session.workspace else { throw CocoaError(.fileNoSuchFile) }
        return URL(fileURLWithPath: path, isDirectory: true).canonicalized.path
    }

    /// `worktrees.reuse` in the file as parsed JSON (a bool or a table), nil when absent.
    func reuse(in url: URL) -> Any? {
        (ManagerFixture.json(url)?["worktrees"] as? [String: Any])?["reuse"]
    }

    func update(_ r: Rig, _ key: ProjectSettingKey, user: SettingChange? = nil, shared: SettingChange? = nil) async throws -> Project {
        try await r.f.update(r.project, key, user: user, shared: shared)
    }

    func expectRefused(_ r: Rig, _ key: ProjectSettingKey, _ value: ProjectSettingValue, sourceLocation: SourceLocation = #_sourceLocation) async {
        await #expect(sourceLocation: sourceLocation) {
            try await update(r, key, user: .set(value))
        } throws: { ($0 as? ProtocolError)?.code == .invalidRequest }
        #expect(ManagerFixture.text(r.f.localFile) == nil, sourceLocation: sourceLocation)
    }

    /// The counts the store publishes once the manager's pending count updates ran.
    func counts(_ r: Rig) async -> WorktreePoolCounts? {
        await r.manager.poolCountsPublished(r.project.id)
        return await r.f.store.project(r.project.id)?.worktreePool
    }

    // MARK: Settings entries

    @Test func entriesInheritTheBuiltInDefaultsOverTheGlobalLayer() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let settings = try #require(await r.f.store.project(r.project.id)?.settings)
        // The fixture's global config says `"reuse": true`; the rest is built in.
        #expect(settings[.reuseWorktrees].inherited == .bool(true))
        #expect(settings[.poolMaxFree].inherited == .int(4))
        #expect(settings[.poolIdleDays].inherited == .int(7))
        #expect(settings[.poolWipe].inherited == .strings([]))
        #expect(settings[.poolMaxFree].user == nil && settings[.poolMaxFree].shared == nil)
    }

    @Test func aBoolFormInTheSharedFileReadsAsEnabledOnly() async throws {
        let r = try await rig(repoConfig: #"{"worktrees": {"reuse": false}}"#)
        defer { r.f.temp.remove() }
        let settings = try #require(await r.f.store.project(r.project.id)?.settings)
        #expect(settings[.reuseWorktrees].shared == .bool(false))
        #expect(settings[.poolMaxFree].shared == nil)
    }

    @Test func handEditedValuesShowAsThePoolUsesThem() async throws {
        let r = try await rig(repoConfig: #"{"worktrees": {"reuse": {"maxFree": -2, "idleDays": 0, "wipe": [" ", "*.log"]}}}"#)
        defer { r.f.temp.remove() }
        let settings = try #require(await r.f.store.project(r.project.id)?.settings)
        #expect(settings[.poolMaxFree].shared == .int(0))
        #expect(settings[.poolIdleDays].shared == .int(1))
        #expect(settings[.poolWipe].shared == .strings(["*.log"]))
    }

    @Test func aNonGitProjectHasNoPoolEntriesAndRefusesWrites() async throws {
        let f = try await ManagerFixture.make(worktreeReuse: true)
        defer { f.temp.remove() }
        let folder = f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let plain = try await f.manager.addProject(path: folder.path)
        for key: ProjectSettingKey in [.reuseWorktrees, .poolMaxFree, .poolIdleDays, .poolWipe] {
            #expect(plain.settings?.entries[key] == nil)
        }
        await #expect { try await f.update(plain, .poolMaxFree, user: .set(.int(2))) } throws: {
            ($0 as? ProtocolError)?.code == .invalidRequest
        }
        #expect(await f.store.project(plain.id)?.userSettings == nil)
        await #expect { try await f.manager.emptyWorktreePool(plain.id) } throws: { ($0 as? ProtocolError)?.code == .invalidRequest }
        #expect(await f.store.project(plain.id)?.worktreePool == nil)
    }

    // MARK: Writes

    @Test func eachKeyIsWrittenIntoTheTableAndRead() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        _ = try await update(r, .reuseWorktrees, user: .set(.bool(false)))
        _ = try await update(r, .poolMaxFree, user: .set(.int(2)))
        _ = try await update(r, .poolIdleDays, shared: .set(.int(30)))
        let updated = try await update(r, .poolWipe, user: .set(.strings(["*.profraw", "build/*.log"])))
        let local = try #require(reuse(in: r.f.localFile) as? [String: Any])
        #expect(local["enabled"] as? Bool == false && local["maxFree"] as? Int == 2)
        #expect(local["wipe"] as? [String] == ["*.profraw", "build/*.log"])
        #expect((reuse(in: r.f.sharedFile) as? [String: Any])?["idleDays"] as? Int == 30)
        let settings = try #require(updated.settings)
        #expect(settings[.reuseWorktrees].user == .bool(false) && settings[.poolMaxFree].user == .int(2))
        #expect(settings[.poolIdleDays].shared == .int(30) && settings[.poolWipe].user == .strings(["*.profraw", "build/*.log"]))
        let config = try #require(await r.manager.projectSettings.lastConfig(r.project.id))
        #expect(config.worktreeReuse == ResolvedWorktreeReuse(enabled: false, maxFree: 2, idleDays: 30, wipe: ["*.profraw", "build/*.log"]))
        // Removal leaves the rest of the table.
        _ = try await update(r, .poolMaxFree, user: .remove)
        let after = try #require(reuse(in: r.f.localFile) as? [String: Any])
        #expect(after["maxFree"] == nil && after["enabled"] as? Bool == false)
    }

    @Test func aWriteUnderTheBoolFormTurnsItIntoATableKeepingTheFlag() async throws {
        let r = try await rig(repoConfig: "{\n  // keep me\n  \"worktrees\": {\"reuse\": false}\n}\n")
        defer { r.f.temp.remove() }
        let updated = try await update(r, .poolMaxFree, shared: .set(.int(2)))
        let table = try #require(reuse(in: r.f.sharedFile) as? [String: Any])
        #expect(table["enabled"] as? Bool == false && table["maxFree"] as? Int == 2)
        #expect(ManagerFixture.text(r.f.sharedFile)?.contains("// keep me") == true)
        #expect(updated.settings?[.reuseWorktrees].shared == .bool(false))
        #expect(updated.settings?[.poolMaxFree].shared == .int(2))
    }

    @Test func settingTheFlagUnderTheBoolFormReplacesIt() async throws {
        let r = try await rig(repoConfig: #"{"worktrees": {"reuse": false}}"#)
        defer { r.f.temp.remove() }
        _ = try await update(r, .reuseWorktrees, shared: .set(.bool(true)))
        #expect((reuse(in: r.f.sharedFile) as? [String: Any])?["enabled"] as? Bool == true)
    }

    @Test func removingUnderTheBoolForm() async throws {
        let r = try await rig(repoConfig: #"{"worktrees": {"reuse": false, "baseRef": "main"}}"#)
        defer { r.f.temp.remove() }
        // A key the bool doesn't hold: nothing to remove.
        _ = try await update(r, .poolMaxFree, shared: .remove)
        #expect(reuse(in: r.f.sharedFile) as? Bool == false)
        // The flag: the bool goes, the rest of `worktrees` stays.
        let updated = try await update(r, .reuseWorktrees, shared: .remove)
        #expect(reuse(in: r.f.sharedFile) == nil)
        #expect((ManagerFixture.json(r.f.sharedFile)?["worktrees"] as? [String: Any])?["baseRef"] as? String == "main")
        #expect(updated.settings?[.reuseWorktrees].shared == nil)
    }

    @Test func refusals() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        await expectRefused(r, .reuseWorktrees, .string("yes"))
        await expectRefused(r, .poolMaxFree, .bool(true))
        await expectRefused(r, .poolMaxFree, .int(-1))
        await expectRefused(r, .poolMaxFree, .int(WorktreePoolLimits.maxFree + 1))
        await expectRefused(r, .poolIdleDays, .int(0))
        await expectRefused(r, .poolIdleDays, .int(WorktreePoolLimits.maxIdleDays + 1))
        await expectRefused(r, .poolWipe, .string("*.log"))
        await expectRefused(r, .poolWipe, .strings(["  "]))
        await expectRefused(r, .poolWipe, .strings(["a\u{7}"]))
        await expectRefused(r, .poolWipe, .strings([String(repeating: "a", count: WorktreePoolLimits.maxWipeBytes + 1)]))
        await expectRefused(r, .poolWipe, .strings(Array(repeating: "*.a", count: WorktreePoolLimits.maxWipe + 1)))
        // Other keys don't take the new kinds either.
        await expectRefused(r, .tint, .int(1))
        await expectRefused(r, .imageSize, .bool(true))
        // At the edges: accepted.
        _ = try await update(r, .poolMaxFree, user: .set(.int(0)))
        _ = try await update(r, .poolIdleDays, user: .set(.int(WorktreePoolLimits.maxIdleDays)))
        _ = try await update(r, .poolWipe, user: .set(.strings([])))
    }

    // MARK: The pool follows

    @Test func loweringTheCapPrunesTheLeastRecentlyReleasedFreeSlots() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let a = try await create(r, "a")
        let b = try await create(r, "b")
        try await archive(r, a)
        try await archive(r, b)
        await r.manager.setPoolSlots(r.manager.poolSlots(r.project.id).map {
            WorktreePoolSlot(path: $0.path, releasedAt: ManagerFixture.now.addingTimeInterval($0.path == (try? path(a)) ? -60 : 0))
        }, for: r.project.id)
        _ = try await update(r, .poolMaxFree, user: .set(.int(1)))
        #expect(await r.manager.poolSlots(r.project.id).map(\.path) == [try path(b)])
        #expect(!FileManager.default.fileExists(atPath: try path(a)))
        await r.manager.waitForWorktreeCleanups(r.project.id)
    }

    @Test func aHandEditOfTheCapPrunesToo() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let a = try await create(r, "a")
        try await archive(r, a)
        #expect(await r.manager.poolSlots(r.project.id).count == 1)
        try GitFixture.write(#"{"worktrees": {"reuse": {"maxFree": 0}}}"#, to: ".percolator.local.json", in: r.f.repo)
        await r.manager.configFilesChanged(r.project.id)
        #expect(await r.manager.poolSlots(r.project.id).isEmpty)
        await r.manager.waitForWorktreeCleanups(r.project.id)
    }

    @Test func aWipeOrFlagEditPrunesNothing() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let a = try await create(r, "a")
        try await archive(r, a)
        // Idle long past `idleDays`: any prune would take it.
        await r.manager.setPoolSlots(r.manager.poolSlots(r.project.id).map {
            WorktreePoolSlot(path: $0.path, releasedAt: .distantPast)
        }, for: r.project.id)
        _ = try await update(r, .poolWipe, user: .set(.strings(["*.log"])))
        _ = try await update(r, .reuseWorktrees, user: .set(.bool(false)))
        #expect(await r.manager.poolSlots(r.project.id).count == 1)
        #expect(FileManager.default.fileExists(atPath: try path(a)))
    }

    // MARK: Empty Pool

    @Test func aRemovalUnderWayIsNotFoundAndTrashesNothing() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let a = try await create(r, "a")
        try await archive(r, a)
        await r.manager.markRemovingForTesting(r.project.id)
        await #expect { try await r.manager.emptyWorktreePool(r.project.id) } throws: { ($0 as? ProtocolError)?.code == .notFound }
        #expect(FileManager.default.fileExists(atPath: try path(a)))
        #expect(await r.manager.poolSlots(r.project.id).count == 1)
    }

    @Test func emptyingTrashesEveryFreeSlotAndLeavesHeldOnes() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let a = try await create(r, "a")
        let b = try await create(r, "b")
        let held = try await create(r, "held")
        try await archive(r, a)
        try await archive(r, b)
        #expect(await counts(r) == WorktreePoolCounts(free: 2, held: 1))
        let (pathA, pathB, pathHeld) = (try path(a), try path(b), try path(held))
        let result = try await r.manager.emptyWorktreePool(r.project.id)
        #expect(result == WorktreePoolCounts(free: 0, held: 1))
        #expect(await r.manager.poolSlots(r.project.id).map(\.path) == [pathHeld])
        #expect(!FileManager.default.fileExists(atPath: pathA) && !FileManager.default.fileExists(atPath: pathB))
        #expect(FileManager.default.fileExists(atPath: pathHeld))
        #expect(await r.f.store.session(held.id)?.status == .idle)
        // Into the trash, then the cleanup deletes them.
        await r.manager.waitForWorktreeCleanups(r.project.id)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: r.f.paths.worktreeTrashRoot.path))?.isEmpty ?? true)
        let listed = try await WorktreeService().list(repository: r.f.repo).map { URL(fileURLWithPath: $0.path).canonicalized.path }
        #expect(!listed.contains(pathA) && listed.contains(pathHeld))
        #expect(await counts(r) == WorktreePoolCounts(free: 0, held: 1))
        // Nothing free: a no-op.
        #expect(try await r.manager.emptyWorktreePool(r.project.id) == WorktreePoolCounts(free: 0, held: 1))
    }

    @Test func theRequestIsRoutedAndAnswersTheCounts() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let a = try await create(r, "a")
        try await archive(r, a)
        let handler = RequestHandler(
            manager: r.f.manager, store: r.f.store, agents: r.f.agents, terminals: r.f.terminals, hostID: ManagerFixture.host, gate: .test)
        let response = await handler.handle(.projectEmptyWorktreePool(ProjectTarget(projectID: r.project.id)))
        #expect(response == .worktreePool(WorktreePoolCounts(free: 0, held: 0)))
        await r.manager.waitForWorktreeCleanups(r.project.id)
    }

    @Test func limitsRefuseAKeyOutsideThePool() {
        #expect(throws: ProtocolError.self) { try WorktreePoolLimits.validated(.int(1), key: .tint) }
    }

    @Test func aLockedFreeSlotStaysAndIsCounted() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let a = try await create(r, "a")
        try await archive(r, a)
        try await GitFixture.git(["worktree", "lock", try path(a)], in: r.f.repo)
        #expect(try await r.manager.emptyWorktreePool(r.project.id) == WorktreePoolCounts(free: 1, held: 0))
        #expect(FileManager.default.fileExists(atPath: try path(a)))
    }

    @Test func anUnknownOrRemovedProjectIsNotFound() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let unknown = ProjectID(host: r.project.id.host, local: "nope")
        await #expect { try await r.manager.emptyWorktreePool(unknown) } throws: { ($0 as? ProtocolError)?.code == .notFound }
        _ = try await r.manager.removeProject(r.project.id, removeWorktrees: false, force: true)
        await #expect { try await r.manager.emptyWorktreePool(r.project.id) } throws: { ($0 as? ProtocolError)?.code == .notFound }
    }

    // MARK: Counts

    @Test func countsFollowCreateArchiveAndAreNeverSaved() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let a = try await create(r, "a")
        #expect(await counts(r) == WorktreePoolCounts(free: 0, held: 1))
        try await archive(r, a)
        #expect(await counts(r) == WorktreePoolCounts(free: 1, held: 0))
        // A later stored change keeps the live counts.
        _ = try await r.manager.renameProject(ProjectRenameParams(projectID: r.project.id, name: "Renamed"))
        #expect(await r.f.store.project(r.project.id)?.worktreePool == WorktreePoolCounts(free: 1, held: 0))
        let database = try DaemonDatabase.open(at: r.f.paths.databaseFile)
        defer { try? database.close() }
        let row = try #require(try database.read { try $0.projects() }.first { $0.id == r.project.id.description })
        #expect(!String(decoding: row.json, as: UTF8.self).contains("worktreePool"))
    }

    @Test func reconcileAtStartupPublishesTheCounts() async throws {
        let r = try await rig()
        defer { r.f.temp.remove() }
        let a = try await create(r, "a")
        try await archive(r, a)
        await r.f.store.setWorktreePool(r.project.id, nil)
        await r.manager.reconcileWorktreePools()
        #expect(await counts(r) == WorktreePoolCounts(free: 1, held: 0))
    }
}
