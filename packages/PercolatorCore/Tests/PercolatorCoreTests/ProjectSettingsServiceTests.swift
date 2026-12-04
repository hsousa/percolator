import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore
@_spi(Testing) import PercolatorStore

/// `ProjectSettingsService`: settings computed from the layers, kept in memory by `StateStore`, never on disk (#248).
@Suite(.timeLimit(.minutes(1))) struct ProjectSettingsServiceTests {
    /// The fixture's global config plus `extra` top-level members (e.g. `"appearance": {...}`).
    static func writeGlobal(_ f: ManagerFixture, extra: String) throws {
        let json = #"""
        {"claude": {"binaryPath": "\#(f.fake.executable.path)"},
         "env": {"FAKE_CLAUDE_DIR": "\#(f.fake.directory.path)", "CLAUDE_CONFIG_DIR": "\#(f.claudeHome.path)"},
         \#(extra)}
        """#
        try json.write(to: f.paths.configFile, atomically: true, encoding: .utf8)
    }

    static func projectJSON(_ f: ManagerFixture, _ id: ProjectID) throws -> String {
        let database = try DaemonDatabase.open(at: f.paths.databaseFile)
        defer { try? database.close() }
        let row = try #require(try database.read { try $0.projects() }.first { $0.id == id.description })
        return String(decoding: row.json, as: UTF8.self)
    }

    // MARK: Compute

    @Test func computesEveryLayerPerKey() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try Self.writeGlobal(f, extra: ##""appearance": {"tint": "#00000a", "icon": {"symbol": "globe"}}, "agent": {"model": "g"}"##)
        try GitFixture.write(
            ##"{"appearance": {"tint": "#00000b"}, "agent": {"model": "s", "permissionMode": "plan"}}"##, to: ".percolator.json", in: f.repo
        )
        try GitFixture.write(##"{"appearance": {"tint": "#00000c"}, "agent": {"effort": "high"}}"##, to: ".percolator.local.json", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        let settings = try #require(project.settings)

        #expect(settings[.tint] == ProjectSettingEntry(user: .string("#00000C"), shared: .string("#00000B"), inherited: .string("#00000A")))
        #expect(settings[.model] == ProjectSettingEntry(shared: .string("s"), inherited: .string("g")))
        #expect(settings[.effort] == ProjectSettingEntry(user: .string("high")))
        #expect(settings[.icon] == ProjectSettingEntry(inherited: .icon(.symbol("globe"))))
        // Gated and not approved: shown, not applied.
        #expect(settings[.permissionMode] == ProjectSettingEntry(shared: .string("plan"), sharedApplied: false))
        #expect(settings.sharedAvailable)
        #expect(!settings.localFileTracked)
        #expect(settings.effectiveTint == "#00000C")
        #expect(settings.agentDefaults == AgentSettings(model: "s", effort: "high"))
    }

    @Test func tintFallsBackToTheBuiltInCrimson() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(project.settings?[.tint] == ProjectSettingEntry(inherited: .string("#B3122E")))
        #expect(project.settings?[.model] == ProjectSettingEntry())
    }

    @Test func anApprovedSharedPermissionModeIsApplied() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try GitFixture.write(#"{"agent": {"permissionMode": "plan"}}"#, to: ".percolator.json", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(project.settings?[.permissionMode].sharedApplied == false)
        let status = try await f.manager.projectTrust(ProjectTrustTarget(projectID: project.id))
        // `setProjectTrust` refreshes the settings.
        let trusted = try await f.manager.setProjectTrust(SetTrustParams(projectID: project.id, hash: status.hash))
        #expect(trusted.settings?[.permissionMode] == ProjectSettingEntry(shared: .string("plan"), sharedApplied: true))
        #expect(await f.store.project(project.id)?.settings?[.permissionMode].sharedApplied == true)
    }

    @Test func userSettingsFillKeysTheLocalFileDoesNotSet() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try GitFixture.write(##"{"appearance": {"tint": "#00000c"}}"##, to: ".percolator.local.json", in: f.repo)
        let added = try await f.manager.addProject(path: f.repo.path)
        try await f.store.updateProject(added.id) { $0.userSettings = ProjectUserSettings(tint: "#000001", model: "fallback") }
        let service = await f.manager.projectSettings
        #expect(await service.refresh(added.id))
        let settings = try #require(await f.store.project(added.id)?.settings)
        #expect(settings[.tint].user == .string("#00000C"))
        #expect(settings[.model].user == .string("fallback"))
    }

    @Test func aNonGitProjectReadsOnlyUserSettings() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let folder = f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Repo layers are never read outside git.
        try GitFixture.write(##"{"appearance": {"tint": "#00000b"}}"##, to: ".percolator.json", in: folder)
        try GitFixture.write(##"{"appearance": {"tint": "#00000c"}}"##, to: ".percolator.local.json", in: folder)
        let added = try await f.manager.addProject(path: folder.path)
        try await f.store.updateProject(added.id) { $0.userSettings = ProjectUserSettings(tint: "#00000d", icon: .symbol("leaf")) }
        let service = await f.manager.projectSettings
        await service.refresh(added.id)
        let settings = try #require(await f.store.project(added.id)?.settings)
        #expect(settings[.tint] == ProjectSettingEntry(user: .string("#00000D"), inherited: .string("#B3122E")))
        #expect(settings[.icon] == ProjectSettingEntry(user: .icon(.symbol("leaf"))))
        #expect(!settings.sharedAvailable && !settings.localFileTracked)
    }

    @Test func aTrackedLocalFileIsReported() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try GitFixture.write(#"{"agent": {"model": "m"}}"#, to: ".percolator.local.json", in: f.repo)
        try await GitFixture.commitAll("local", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(project.settings?.localFileTracked == true)
        #expect(project.settings?[.model].user == .string("m"))
    }

    // MARK: Store

    @Test func settingsLiveInMemoryOnlyAndRideTheSnapshot() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try GitFixture.write(##"{"appearance": {"tint": "#00000c"}}"##, to: ".percolator.local.json", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(project.settings != nil)
        #expect(!(try Self.projectJSON(f, project.id)).contains("settings"))
        // A later mutation keeps the in-memory settings and still doesn't write them.
        let renamed = try await f.store.updateProject(project.id) { $0.name = "renamed" }
        #expect(renamed.settings == project.settings)
        #expect(!(try Self.projectJSON(f, project.id)).contains("settings"))
        #expect(await f.store.snapshot.projects.first { $0.id == project.id }?.settings == project.settings)
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        _ = try await reloaded.load()
        #expect(await reloaded.project(project.id)?.settings == nil)
    }

    @Test func refreshPublishesOnlyWhenSettingsChange() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let service = await f.manager.projectSettings
        var events = f.hub.subscribe().makeAsyncIterator()
        #expect(await service.refresh(project.id) == false)
        try GitFixture.write(##"{"appearance": {"tint": "#00000c"}}"##, to: ".percolator.local.json", in: f.repo)
        #expect(await service.refresh(project.id))
        #expect(await service.refresh(project.id) == false)
        // A marker after the refreshes: exactly one upsert of the project came before it.
        try await f.store.updateProject(project.id) { $0.name = "marker" }
        var upserts: [Project] = []
        while let event = await events.next() {
            guard case .projectUpserted(let upserted) = event.event, upserted.id == project.id else { continue }
            if upserted.name == "marker" { break }
            upserts.append(upserted)
        }
        #expect(upserts.count == 1)
        #expect(upserts.first?.settings?[.tint].user == .string("#00000C"))
    }

    @Test func setSettingsIsSilentWhenUnchangedAndForUnknownProjects() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let settings = project.settings
        #expect(await f.store.setSettings(project.id, settings) == false)
        #expect(await f.store.setSettings(ProjectID(host: ManagerFixture.host, local: "ghost"), settings) == false)
        #expect(await f.store.setSettings(project.id, nil))
        #expect(await f.store.project(project.id)?.settings == nil)
    }

    @Test func refreshRemembersThePreviousConfig() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let service = await f.manager.projectSettings
        #expect(await service.lastConfig(project.id)?.agentModel == nil)
        try GitFixture.write(#"{"agent": {"model": "sonnet"}}"#, to: ".percolator.local.json", in: f.repo)
        let result = await service.refreshReportingPrevious(project.id)
        #expect(result.changed)
        #expect(result.previous != nil && result.previous?.agentModel == nil)
        #expect(await service.lastConfig(project.id)?.agentModel == "sonnet")
    }

    /// A refresh between a write and `update` (the watcher's) already reconciled from the config before the write, so
    /// `update` reports the config that refresh recorded: a reconcile from it is then a no-op.
    @Test func updateReportsThePreviousConfigOfAnInterveningRefresh() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let service = await f.manager.projectSettings
        try GitFixture.write(#"{"agent": {"model": "sonnet"}}"#, to: ".percolator.local.json", in: f.repo)
        let refreshed = await service.refreshReportingPrevious(project.id)
        #expect(refreshed.previous?.agentModel == nil)
        let recorded = await service.lastConfig(project.id)
        let result = try await service.update(project.id) { $0.userSettings = ProjectUserSettings(effort: "low") }
        #expect(result.changed)
        #expect(result.previous == recorded && result.previous?.agentModel == "sonnet")
    }

    @Test func refreshAllComputesEveryProject() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = await f.store.setSettings(project.id, nil)
        await f.manager.refreshAllSettings()
        #expect(await f.store.project(project.id)?.settings?.sharedAvailable == true)
    }
}
