import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `project.updateSetting` edge cases (#248): a stripped tracked-local gated value (`userApplied`), the re-pin guard,
/// a non-fatal exclude failure, the fallback flush reading the current `userSettings`, one upsert per change.
@Suite(.timeLimit(.minutes(1))) struct UpdateSettingGuardsTests {
    /// Commits `.percolator.local.json` with `text`, so git tracks it.
    static func trackedLocal(_ f: ManagerFixture, _ text: String) async throws {
        try GitFixture.write(text, to: ".percolator.local.json", in: f.repo)
        try await GitFixture.commitAll("local", in: f.repo)
    }

    static func approve(_ f: ManagerFixture, _ project: Project) async throws -> Project {
        let status = try await f.manager.projectTrust(ProjectTarget(projectID: project.id))
        return try await f.manager.setProjectTrust(SetTrustParams(projectID: project.id, hash: status.hash))
    }

    /// The `project.upserted` events for `id` that `body` publishes, in order.
    static func upserts(_ f: ManagerFixture, _ id: ProjectID, during body: () async throws -> Void) async throws -> [Project] {
        var events = f.hub.subscribe().makeAsyncIterator()
        try await body()
        try await f.store.updateProject(id) { $0.name = "marker" }
        var projects: [Project] = []
        while let event = await events.next() {
            guard case .projectUpserted(let upserted) = event.event, upserted.id == id else { continue }
            if upserted.name == "marker" { break }
            projects.append(upserted)
        }
        return projects
    }

    // MARK: userApplied

    @Test func aStrippedTrackedLocalPermissionModeIsNotApplied() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try GitFixture.write(#"{"agent": {"permissionMode": "default"}}"#, to: ".percolator.json", in: f.repo)
        try await Self.trackedLocal(f, #"{"agent": {"permissionMode": "plan", "model": "opus"}}"#)
        let project = try await f.manager.addProject(path: f.repo.path)
        let entry = try #require(project.settings?[.permissionMode])
        #expect(entry == ProjectSettingEntry(user: .string("plan"), userApplied: false, shared: .string("default"), sharedApplied: false))
        #expect(entry.effective == nil)
        // A key that isn't gated applies from a tracked file all the same.
        #expect(project.settings?[.model].userApplied == true)
        let trusted = try await Self.approve(f, project)
        #expect(trusted.settings?[.permissionMode].userApplied == true)
        #expect(trusted.settings?.agentDefaults.permissionMode == "plan")
    }

    /// A stripped tracked-local value lets the fallback apply (the merge's next layer): it's what the entry shows.
    @Test func aStrippedTrackedLocalValueShowsTheFallbackAsApplied() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try await Self.trackedLocal(f, #"{"agent": {"permissionMode": "plan"}}"#)
        let added = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.store.updateProject(added.id) { $0.userSettings = ProjectUserSettings(permissionMode: "acceptEdits") }
        await f.manager.projectSettings.refresh(added.id)
        let settings = try #require(await f.store.project(added.id)?.settings)
        #expect(settings[.permissionMode] == ProjectSettingEntry(user: .string("acceptEdits")))
        #expect(settings.agentDefaults.permissionMode == "acceptEdits")
        #expect(await f.manager.projectSettings.lastConfig(added.id)?.permissionMode == "acceptEdits")
    }

    @Test func aFallbackPermissionModeIsAppliedAndAnUnpinnedUntrackedOneIsNot() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try await Self.trackedLocal(f, #"{"version": 1}"#)
        let added = try await f.manager.addProject(path: f.repo.path)
        // The fallback (`userSettings`) is the source: always applied, even with a tracked local file.
        _ = try await f.store.updateProject(added.id) { $0.userSettings = ProjectUserSettings(permissionMode: "plan") }
        await f.manager.projectSettings.refresh(added.id)
        #expect(await f.store.project(added.id)?.settings?[.permissionMode] == ProjectSettingEntry(user: .string("plan")))

        let other = try await ManagerFixture.make()
        defer { other.temp.remove() }
        try GitFixture.write(#"{"agent": {"permissionMode": "plan"}}"#, to: ".percolator.local.json", in: other.repo)
        // Not the daemon's write and never approved (#517).
        let untracked = try await other.manager.addProject(path: other.repo.path)
        #expect(untracked.settings?[.permissionMode] == ProjectSettingEntry(user: .string("plan"), userApplied: false))
    }

    @Test func aGatedUserWriteToATrackedLocalFileRepinsOnlyWhenTrustedBefore() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try await Self.trackedLocal(f, #"{"agent": {"permissionMode": "plan"}}"#)
        let project = try await Self.approve(f, try await f.manager.addProject(path: f.repo.path))
        let old = try #require(project.trustedConfigHash)
        let updated = try await f.update(project, .permissionMode, user: .set(.string("acceptEdits")))
        let status = try await f.manager.projectTrust(ProjectTarget(projectID: project.id))
        #expect(status.state == .trusted)
        #expect(updated.trustedConfigHash == status.hash && updated.trustedConfigHash != old)
        #expect(updated.settings?[.permissionMode] == ProjectSettingEntry(user: .string("acceptEdits")))

        let g = try await ManagerFixture.make()
        defer { g.temp.remove() }
        try await Self.trackedLocal(g, #"{"agent": {"permissionMode": "plan"}}"#)
        let untrusted = try await g.manager.addProject(path: g.repo.path)
        let written = try await g.update(untrusted, .permissionMode, user: .set(.string("acceptEdits")))
        #expect(written.trustedConfigHash == nil)
        #expect(written.settings?[.permissionMode] == ProjectSettingEntry(user: .string("acceptEdits"), userApplied: false))
    }

    // MARK: Re-pin guard

    @Test func theRepinIsRefusedWhenAnotherGatedItemChanged() {
        let shared = ConfigLoader.repositoryFileName
        let local = ConfigLoader.localFileName
        let mode = TrustItem(file: shared, key: "agent.permissionMode", value: "plan")
        let env = TrustItem(file: shared, key: "env.PATH", value: "/evil")
        let localMode = TrustItem(file: local, key: "agent.permissionMode", value: "plan")
        func repin(_ before: [TrustItem], _ after: [TrustItem], _ files: Set<String>) -> Bool {
            SessionManager.repinAllowed(before: before, after: after, writtenFiles: files)
        }
        #expect(repin([mode], [mode.with(value: "acceptEdits")], [shared]))
        #expect(repin([], [mode], [shared]))
        #expect(repin([mode], [], [shared]))
        // An item the write didn't make appeared, changed or went: the person never saw it.
        #expect(!repin([mode], [mode.with(value: "acceptEdits"), env], [shared]))
        #expect(!repin([mode, env], [mode.with(value: "acceptEdits"), env.with(value: "/x")], [shared]))
        #expect(!repin([mode, env], [mode], [shared]))
        // The same key in a file the request didn't write.
        #expect(!repin([mode], [mode, localMode], [shared]))
        #expect(repin([mode], [mode, localMode], [local]))
        #expect(repin([mode], [mode.with(value: "x"), localMode], [shared, local]))
    }

    // MARK: Exclude failure

    @Test func anExcludeFailureIsLoggedNotFatal() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let info = f.repo.appending(path: ".git/info")
        try? FileManager.default.removeItem(at: info)
        try Data("not a directory".utf8).write(to: info)
        let updated = try await f.update(project, .model, user: .set(.string("opus")))
        #expect(ManagerFixture.value(.model, in: f.localFile) == "opus")
        #expect(updated.settings?[.model].user == .string("opus"))
        #expect(await f.store.project(project.id)?.settings?[.model].user == .string("opus"))
    }

    // MARK: Fallback flush

    @Test func theFlushReadsTheCurrentFallbackNotTheRequestsSnapshot() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let added = try await f.manager.addProject(path: f.repo.path)
        let stale = try await f.store.updateProject(added.id) {
            $0.userSettings = ProjectUserSettings(model: "fallback", effort: "low")
        }
        // Between the request's snapshot and the flush, `effort` leaves the fallback.
        _ = try await f.store.updateProject(added.id) { $0.userSettings = ProjectUserSettings(model: "fallback") }
        let clear = try await f.manager.writeLayers(user: .set(.string("#000001")), shared: nil, key: .tint, project: stale, keepsModeOut: false).mutation
        #expect(ManagerFixture.value(.model, in: f.localFile) == "fallback")
        #expect(ManagerFixture.value(.effort, in: f.localFile) == nil)
        // Compare-and-clear: a key added after the read stays in the fallback.
        var project = try #require(await f.store.project(added.id))
        project.userSettings?.permissionMode = "plan"
        let mutate = try #require(clear)
        mutate(&project)
        #expect(project.userSettings == ProjectUserSettings(permissionMode: "plan"))
    }

    /// Flushing a gated fallback key into a tracked local file would add an unapproved item and flip the trust to
    /// `changed`: it stays in the fallback instead.
    @Test func theFlushKeepsAGatedKeyOutOfATrackedLocalFile() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try GitFixture.write(#"{"agent": {"permissionMode": "plan"}}"#, to: ".percolator.json", in: f.repo)
        try await Self.trackedLocal(f, #"{"agent": {"model": "opus"}}"#)
        let added = try await Self.approve(f, try await f.manager.addProject(path: f.repo.path))
        let project = try await f.store.updateProject(added.id) {
            $0.userSettings = ProjectUserSettings(effort: "low", permissionMode: "acceptEdits")
        }
        await f.manager.projectSettings.refresh(added.id)
        let updated = try await f.update(project, .tint, user: .set(.string("#000001")))
        #expect(ManagerFixture.value(.effort, in: f.localFile) == "low")
        #expect(ManagerFixture.value(.permissionMode, in: f.localFile) == nil)
        #expect(updated.userSettings == ProjectUserSettings(permissionMode: "acceptEdits"))
        #expect(updated.trustedConfigHash == added.trustedConfigHash)
        #expect(try await f.manager.projectTrust(ProjectTarget(projectID: added.id)).state == .trusted)
        #expect(updated.settings?[.permissionMode].user == .string("acceptEdits"))
        #expect(updated.settings?[.permissionMode].userApplied == true)
    }

    // MARK: Save failure

    /// A read-only project directory makes the store's atomic write fail.
    static func readOnly(_ f: ManagerFixture, _ id: ProjectID) throws -> URL {
        let directory = f.paths.projectDirectory(id)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        return directory
    }

    static func restore(_ directory: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    private func expectCode(_ code: ProtocolError.Code, _ body: () async throws -> Project) async {
        do {
            _ = try await body()
            Issue.record("expected \(code)")
        } catch let error as ProtocolError {
            #expect(error.code == code)
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func aNonGitSaveFailureIsAnInternalErrorAndChangesNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let folder = f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = try await f.manager.addProject(path: folder.path)
        let directory = try Self.readOnly(f, project.id)
        defer { Self.restore(directory) }
        await expectCode(.internalError) { try await f.update(project, .model, user: .set(.string("opus"))) }
        let stored = try #require(await f.store.project(project.id))
        #expect(stored.userSettings == nil)
        #expect(stored.settings == project.settings)
    }

    @Test func aRepinningShareWhoseSaveFailsKeepsTheHashAndShowsTheFile() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await UpdateSettingEffectsTests.gatedProject(f, approve: true)
        let directory = try Self.readOnly(f, project.id)
        defer { Self.restore(directory) }
        await expectCode(.internalError) { try await f.update(project, .permissionMode, shared: .set(.string("acceptEdits"))) }
        let stored = try #require(await f.store.project(project.id))
        #expect(stored.trustedConfigHash == project.trustedConfigHash)
        // The file was written but the trust not re-pinned: the new value shows, unapproved.
        #expect(ManagerFixture.value(.permissionMode, in: f.repo.appending(path: ".percolator.json")) == "acceptEdits")
        #expect(stored.settings?[.permissionMode] == ProjectSettingEntry(shared: .string("acceptEdits"), sharedApplied: false))
    }

    // MARK: One upsert per change

    @Test func aNonGitSetPublishesOneUpsertWithItsSettings() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let folder = f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = try await f.manager.addProject(path: folder.path)
        let upserts = try await Self.upserts(f, project.id) {
            _ = try await f.update(project, .model, user: .set(.string("opus")))
        }
        #expect(upserts.count == 1)
        #expect(upserts.first?.userSettings == ProjectUserSettings(model: "opus"))
        #expect(upserts.first?.settings?[.model].user == .string("opus"))
    }

    @Test func aRepinningSharePublishesOneUpsert() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await UpdateSettingEffectsTests.gatedProject(f, approve: true)
        var updated: Project?
        let upserts = try await Self.upserts(f, project.id) {
            updated = try await f.update(project, .permissionMode, shared: .set(.string("acceptEdits")))
        }
        #expect(upserts.count == 1)
        #expect(upserts.first?.trustedConfigHash == updated?.trustedConfigHash)
        #expect(upserts.first?.trustedConfigHash != project.trustedConfigHash)
        #expect(upserts.first?.settings?[.permissionMode] == ProjectSettingEntry(shared: .string("acceptEdits")))
    }

    @Test func aFallbackFlushPublishesOneUpsert() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let added = try await f.manager.addProject(path: f.repo.path)
        // Exclude the file first, outside the counted window (it publishes nothing anyway).
        try await GitExclude.ensureLocalFileExcluded(root: f.repo)
        let project = try await f.store.updateProject(added.id) { $0.userSettings = ProjectUserSettings(model: "fallback") }
        await f.manager.projectSettings.refresh(added.id)
        let upserts = try await Self.upserts(f, project.id) {
            _ = try await f.update(project, .effort, user: .set(.string("high")))
        }
        #expect(upserts.count == 1)
        #expect(upserts.first?.userSettings == nil)
        #expect(upserts.first?.settings?[.model].user == .string("fallback"))
        #expect(upserts.first?.settings?[.effort].user == .string("high"))
    }

    @Test func addReadsTheConfigOnce() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(await f.manager.projectSettings.resolveCount == 1)
        #expect(await f.manager.projectSettings.lastConfig(project.id) != nil)
        #expect(project.settings?[.tint].inherited == .string("#B3122E"))
    }
}

extension TrustItem {
    func with(value: String) -> TrustItem { TrustItem(file: file, key: key, value: value) }
}
