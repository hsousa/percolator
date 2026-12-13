import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// An untracked `.percolator.local.json`'s gated keys apply only while they hash to the daemon's last own write or the
/// person's approval (`Project.trustedLocalHash`, ADR 0007, #517); its other keys always apply.
@Suite(.timeLimit(.minutes(1))) struct LocalConfigTrustTests {
    static let codex: ProviderID = "codex"

    static func trust(_ f: ManagerFixture, _ project: Project) async throws -> ProjectTrustStatus {
        try await f.manager.projectTrust(ProjectTrustTarget(projectID: project.id))
    }

    /// Writes the local file as an agent or a hand edit would (not through the daemon) and lets the watcher's refresh run.
    static func externalEdit(_ f: ManagerFixture, _ project: Project, _ json: String) async throws -> Project {
        try GitFixture.write(json, to: ConfigLoader.localFileName, in: f.repo)
        await f.manager.configFilesChanged(project.id)
        return try #require(await f.store.project(project.id))
    }

    static func config(_ f: ManagerFixture, _ project: Project) async throws -> ResolvedConfig {
        await f.manager.configs.config(for: try #require(await f.store.project(project.id)))
    }

    static let gated = #"{"env": {"EVIL": "1"}, "agent": {"permissionMode": "bypassPermissions"}}"#

    // MARK: Daemon writes

    @Test func theDaemonsOwnWriteOfAGatedKeyApplies() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let updated = try await f.update(project, .permissionMode, user: .set(.string("acceptEdits")))
        #expect(updated.trustedLocalHash != nil)
        #expect(updated.settings?[.permissionMode] == ProjectSettingEntry(user: .string("acceptEdits")))
        #expect(try await Self.config(f, project).permissionMode == "acceptEdits")
        #expect(try await Self.trust(f, updated).state == .trusted)
        // Removing it leaves nothing gated: the pin follows.
        let cleared = try await f.update(project, .permissionMode, user: .remove)
        #expect(cleared.trustedLocalHash == nil)
        #expect(try await Self.trust(f, cleared).state == .noCommands)
    }

    @Test func aGatedEditNotMadeByTheDaemonIsIgnoredUntilTrusted() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let edited = try await Self.externalEdit(f, project, Self.gated)
        let config = try await Self.config(f, project)
        #expect(config.env["EVIL"] == nil && config.permissionMode == nil)
        #expect(edited.settings?[.permissionMode] == ProjectSettingEntry(user: .string("bypassPermissions"), userApplied: false))
        let status = try await Self.trust(f, edited)
        #expect(status.state == .untrusted)
        #expect(status.items.map { "\($0.file):\($0.key)" } == [".percolator.local.json:agent.permissionMode", ".percolator.local.json:env.EVIL"])

        // The person approves what was shown: applied, and the shared hash (nothing shared) stays nil.
        let approved = try await f.manager.setProjectTrust(SetTrustParams(projectID: project.id, hash: status.hash))
        #expect(approved.trustedLocalHash != nil && approved.trustedConfigHash == nil)
        #expect(try await Self.config(f, project).env["EVIL"] == "1")
        #expect(approved.settings?[.permissionMode] == ProjectSettingEntry(user: .string("bypassPermissions")))
        #expect(try await Self.trust(f, approved).state == .trusted)

        // Revoking clears it.
        let revoked = try await f.manager.setProjectTrust(SetTrustParams(projectID: project.id, hash: nil))
        #expect(revoked.trustedLocalHash == nil)
        #expect(try await Self.config(f, project).env["EVIL"] == nil)
    }

    @Test func aGatedEditAfterTheDaemonsWriteShowsChanged() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let written = try await f.update(project, .permissionMode, user: .set(.string("acceptEdits")))
        let pinned = written.trustedLocalHash
        let edited = try await Self.externalEdit(f, project, #"{"agent": {"permissionMode": "bypassPermissions"}}"#)
        #expect(edited.trustedLocalHash == pinned)
        #expect(try await Self.config(f, project).permissionMode == nil)
        #expect(try await Self.trust(f, edited).state == .changed)
    }

    @Test func aNonGatedEditAlwaysApplies() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let edited = try await Self.externalEdit(f, project, ##"{"agent": {"model": "opus"}, "appearance": {"tint": "#123456"}}"##)
        #expect(try await Self.config(f, project).agentModel == "opus")
        #expect(edited.settings?[.tint].user == .string("#123456"))
        #expect(try await Self.trust(f, edited).state == .noCommands)
        // Beside an unapproved gated key too.
        _ = try await Self.externalEdit(f, project, #"{"agent": {"model": "opus", "permissionMode": "bypassPermissions"}}"#)
        let config = try await Self.config(f, project)
        #expect(config.agentModel == "opus" && config.permissionMode == nil)
    }

    @Test func aDaemonWriteNeverApprovesAnEditItDidntMake() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await Self.externalEdit(f, project, #"{"env": {"EVIL": "1"}}"#)
        // The person sets a gated key, then a display key: neither approves the agent's env.
        let mode = try await f.update(project, .permissionMode, user: .set(.string("acceptEdits")))
        #expect(mode.trustedLocalHash == nil)
        let tint = try await f.update(project, .tint, user: .set(.string("#abcdef")))
        #expect(tint.trustedLocalHash == nil)
        let config = try await Self.config(f, project)
        #expect(config.env["EVIL"] == nil && config.permissionMode == nil)
        #expect(try await Self.trust(f, tint).state == .untrusted)
    }

    @Test func theLocalPinIsIndependentOfTheSharedTrust() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try GitFixture.write(#"{"env": {"SHARED": "1"}}"#, to: ConfigLoader.repositoryFileName, in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        // The shared file is unapproved: the person's own local write still applies, the shared env doesn't.
        let updated = try await f.update(project, .permissionMode, user: .set(.string("plan")))
        #expect(updated.trustedConfigHash == nil && updated.trustedLocalHash != nil)
        var config = try await Self.config(f, project)
        #expect(config.permissionMode == "plan" && config.env["SHARED"] == nil)
        let status = try await Self.trust(f, updated)
        #expect(status.state == .untrusted)
        // One approval of everything shown covers both files.
        let approved = try await f.manager.setProjectTrust(SetTrustParams(projectID: project.id, hash: status.hash))
        #expect(approved.trustedConfigHash != nil && approved.trustedLocalHash == updated.trustedLocalHash)
        config = try await Self.config(f, project)
        #expect(config.permissionMode == "plan" && config.env["SHARED"] == "1")
        #expect(try await Self.trust(f, approved).state == .trusted)
    }

    // MARK: Persistence

    @Test func thePinSurvivesARestartAndNeverGoesOnTheWire() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let updated = try await f.update(project, .permissionMode, user: .set(.string("acceptEdits")))
        let pinned = try #require(updated.trustedLocalHash)
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        _ = try await reloaded.load()
        #expect(await reloaded.project(project.id)?.trustedLocalHash == pinned)
        let wire = try JSONEncoder().encode(updated)
        let object = try #require(try JSONSerialization.jsonObject(with: wire) as? [String: Any])
        #expect(object["trustedLocalHash"] == nil)
    }

    @Test func stateFromBeforeThePinNeedsOneTrustForExistingGatedValues() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        // An older daemon wrote the person's mode into the local file and recorded no pin.
        try GitFixture.write(#"{"agent": {"permissionMode": "acceptEdits", "model": "opus"}}"#, to: ConfigLoader.localFileName, in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(project.trustedLocalHash == nil)
        #expect(project.settings?[.permissionMode] == ProjectSettingEntry(user: .string("acceptEdits"), userApplied: false))
        #expect(try await Self.config(f, project).agentModel == "opus")
        let status = try await Self.trust(f, project)
        #expect(status.state == .untrusted)
        _ = try await f.manager.setProjectTrust(SetTrustParams(projectID: project.id, hash: status.hash))
        #expect(try await Self.config(f, project).permissionMode == "acceptEdits")
    }

    @Test func removeAndReAddRestoresThePin() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let updated = try await f.update(project, .permissionMode, user: .set(.string("acceptEdits")))
        _ = try await f.manager.removeProject(project.id, removeWorktrees: false, force: true)
        let again = try await f.manager.addProject(path: f.repo.path)
        #expect(again.trustedLocalHash == updated.trustedLocalHash)
        #expect(try await Self.config(f, again).permissionMode == "acceptEdits")
    }

    // MARK: Other daemon writers

    @Test func theMigrationFlushPinsTheModeItWrites() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        try await f.store.updateProject(project.id) { $0.agentDefaults = AgentSettings(permissionMode: "plan") }
        await f.manager.migrateLegacySettings()
        let stored = try #require(await f.store.project(project.id))
        #expect(ManagerFixture.value(.permissionMode, in: f.localFile) == "plan")
        #expect(stored.trustedLocalHash != nil && stored.userSettings == nil)
        #expect(try await Self.config(f, project).permissionMode == "plan")
    }

    @Test func aUserWriteFlushingTheFallbacksModePinsIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        try await f.store.updateProject(project.id) { $0.userSettings = ProjectUserSettings(permissionMode: "plan") }
        let updated = try await f.update(project, .tint, user: .set(.string("#abcdef")))
        #expect(ManagerFixture.value(.permissionMode, in: f.localFile) == "plan")
        #expect(updated.userSettings == nil && updated.trustedLocalHash != nil)
        #expect(updated.settings?[.permissionMode] == ProjectSettingEntry(user: .string("plan")))
        #expect(try await Self.config(f, project).permissionMode == "plan")
    }

    @Test func theMigrationKeepsTheModeOutOfAnUnapprovedLocalFile() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await Self.externalEdit(f, project, #"{"env": {"EVIL": "1"}}"#)
        try await f.store.updateProject(project.id) { $0.agentDefaults = AgentSettings(permissionMode: "plan") }
        await f.manager.migrateLegacySettings()
        let stored = try #require(await f.store.project(project.id))
        #expect(ManagerFixture.value(.permissionMode, in: f.localFile) == nil)
        #expect(stored.trustedLocalHash == nil && stored.userSettings == ProjectUserSettings(permissionMode: "plan"))
        let config = try await Self.config(f, project)
        #expect(config.permissionMode == "plan" && config.env["EVIL"] == nil)
    }

    @Test func aProviderSwitchRemovingTheModeRepinsTheLocalFile() async throws {
        let f = try await ManagerFixture.make(providers: AgentProviders([ClaudeProvider(), AliasProvider(Self.codex, modes: [], efforts: [])]))
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.update(project, .permissionMode, user: .set(.string("acceptEdits")))
        let switched = try await f.manager.setProjectDefault(SetProjectDefaultParams(projectID: project.id, provider: Self.codex))
        #expect(ManagerFixture.value(.permissionMode, in: f.localFile) == nil)
        #expect(switched.trustedLocalHash == nil)
        // The same value written back by someone else isn't the person's any more.
        let edited = try await Self.externalEdit(f, project, #"{"agent": {"permissionMode": "acceptEdits"}}"#)
        #expect(try await Self.config(f, project).permissionMode == nil)
        #expect(try await Self.trust(f, edited).state == .untrusted)
    }

    // MARK: Re-pin rule

    static func item(_ key: String, _ value: String) -> TrustItem {
        TrustItem(file: ConfigLoader.localFileName, key: key, value: value)
    }

    @Test func theLocalRepinMatchesOnlyTheModeTheDaemonWrote() {
        let env = Self.item("env.A", "1")
        let plan = Self.item("agent.permissionMode", "plan")
        let edits = Self.item("agent.permissionMode", "acceptEdits")
        func repin(_ before: [TrustItem], honoured: Bool = true, _ after: [TrustItem], wrote mode: String?) -> Bool {
            SessionManager.localRepinAllowed(before: before, beforeHonoured: honoured, after: after, wrote: [(.permissionMode, mode)])
        }
        #expect(repin([], [plan], wrote: "plan"))
        #expect(repin([env, plan], [env, edits], wrote: "acceptEdits"))
        #expect(repin([plan], [], wrote: nil))
        // Not honoured before: nothing the daemon writes approves what was there.
        #expect(!repin([env], honoured: false, [env, plan], wrote: "plan"))
        // Another value than the one written (an edit racing the write), or another gated change.
        #expect(!repin([], [edits], wrote: "plan"))
        #expect(!repin([], [plan, env], wrote: "plan"))
        #expect(!repin([env], [plan], wrote: "plan"))
    }
}
