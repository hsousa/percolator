import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// What a `project.updateSetting` write does beyond the files: trust re-pin, the exclude entry, the migration fallback
/// flush, agent reconciles and the upsert it publishes (#248).
@Suite(.timeLimit(.minutes(1))) struct UpdateSettingEffectsTests {
    // MARK: Trust re-pin

    /// A project whose `.percolator.json` asks for `plan` (a gated item), with the trust state the test wants.
    static func gatedProject(_ f: ManagerFixture, approve: Bool) async throws -> Project {
        try GitFixture.write(#"{"agent": {"permissionMode": "plan"}}"#, to: ".percolator.json", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        guard approve else { return project }
        let status = try await f.manager.projectTrust(ProjectTrustTarget(projectID: project.id))
        return try await f.manager.setProjectTrust(SetTrustParams(projectID: project.id, hash: status.hash))
    }

    static func trust(_ f: ManagerFixture, _ project: Project) async throws -> ProjectTrustStatus {
        try await f.manager.projectTrust(ProjectTrustTarget(projectID: project.id))
    }

    @Test func sharingAGatedValueOnATrustedProjectRepinsTheHash() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await Self.gatedProject(f, approve: true)
        let old = project.trustedConfigHash
        let updated = try await f.update(project, .permissionMode, shared: .set(.string("acceptEdits")))
        let status = try await Self.trust(f, updated)
        #expect(status.state == .trusted)
        #expect(updated.trustedConfigHash == status.hash && updated.trustedConfigHash != old)
        #expect(updated.settings?[.permissionMode] == ProjectSettingEntry(shared: .string("acceptEdits"), sharedApplied: true))
        // Removing the only gated item leaves nothing to approve.
        let cleared = try await f.update(project, .permissionMode, shared: .remove)
        #expect(cleared.trustedConfigHash == nil)
        #expect(try await Self.trust(f, cleared).state == .noCommands)
    }

    @Test func sharingAGatedValueWithNoCommandsPinsIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(try await Self.trust(f, project).state == .noCommands)
        let updated = try await f.update(project, .permissionMode, shared: .set(.string("plan")))
        #expect(updated.trustedConfigHash != nil)
        #expect(try await Self.trust(f, updated).state == .trusted)
        #expect(updated.settings?[.permissionMode].sharedApplied == true)
    }

    @Test func anUntrustedProjectKeepsItsHash() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await Self.gatedProject(f, approve: false)
        let updated = try await f.update(project, .permissionMode, shared: .set(.string("acceptEdits")))
        #expect(updated.trustedConfigHash == nil)
        #expect(try await Self.trust(f, updated).state == .untrusted)
        // `sharedApplied` false for an unapproved shared permission mode.
        #expect(updated.settings?[.permissionMode] == ProjectSettingEntry(shared: .string("acceptEdits"), sharedApplied: false))
    }

    @Test func aChangedProjectKeepsItsHash() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await Self.gatedProject(f, approve: true)
        let approved = project.trustedConfigHash
        // Someone edits the committed file: the approval no longer matches.
        try GitFixture.write(#"{"agent": {"permissionMode": "default"}}"#, to: ".percolator.json", in: f.repo)
        #expect(try await Self.trust(f, project).state == .changed)
        let updated = try await f.update(project, .permissionMode, shared: .set(.string("acceptEdits")))
        #expect(updated.trustedConfigHash == approved)
        #expect(try await Self.trust(f, updated).state == .changed)
    }

    @Test func sharingTintNeverTouchesTheHash() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await Self.gatedProject(f, approve: true)
        let updated = try await f.update(project, .tint, shared: .set(.string("#000001")))
        #expect(updated.trustedConfigHash == project.trustedConfigHash)
        #expect(try await Self.trust(f, updated).state == .trusted)
        let untrusted = try await Self.gatedProject(f, approve: false)
        _ = try await f.manager.setProjectTrust(SetTrustParams(projectID: untrusted.id, hash: nil))
        let shared = try await f.update(untrusted, .tint, shared: .set(.string("#000002")))
        #expect(shared.trustedConfigHash == nil)
    }

    // MARK: Exclude, tracked local file

    @Test func theUserWriteExcludesTheLocalFileOnce() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.update(project, .tint, user: .set(.string("#000001")))
        _ = try await f.update(project, .model, user: .set(.string("opus")))
        let exclude = try String(contentsOf: f.repo.appending(path: ".git/info/exclude"), encoding: .utf8)
        #expect(exclude.components(separatedBy: "\n").filter { $0 == "/.percolator.local.json" }.count == 1)
        #expect(try await GitFixture.git(["status", "--porcelain"], in: f.repo).isEmpty)
    }

    @Test func aTrackedLocalFileIsStillWritten() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try GitFixture.write("{\n  \"version\": 1\n}\n", to: ".percolator.local.json", in: f.repo)
        try await GitFixture.commitAll("local", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        let updated = try await f.update(project, .model, user: .set(.string("opus")))
        #expect(ManagerFixture.value(.model, in: f.localFile) == "opus")
        #expect(updated.settings?.localFileTracked == true)
        #expect(updated.settings?[.model].user == .string("opus"))
    }

    // MARK: Migration fallback

    @Test func theNextUserWriteFlushesTheMigrationFallback() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try GitFixture.write(##"{"appearance": {"tint": "#00000c"}}"##, to: ".percolator.local.json", in: f.repo)
        let added = try await f.manager.addProject(path: f.repo.path)
        let project = try await f.store.updateProject(added.id) {
            $0.userSettings = ProjectUserSettings(tint: "#000001", icon: .symbol("leaf"), model: "fallback", effort: "low")
        }
        let updated = try await f.update(project, .effort, user: .set(.string("high")))
        #expect(updated.userSettings == nil)
        // The file's own tint stays; keys it lacked come from the fallback; the requested key wins over the fallback.
        #expect(ManagerFixture.value(.tint, in: f.localFile) == "#00000c")
        #expect(ManagerFixture.value(.model, in: f.localFile) == "fallback")
        #expect(ManagerFixture.value(.effort, in: f.localFile) == "high")
        #expect((ManagerFixture.json(f.localFile)?["appearance"] as? [String: Any])?["icon"] as? [String: String] == ["symbol": "leaf"])
        #expect(updated.settings?[.model].user == .string("fallback"))
        let json = try ProjectSettingsServiceTests.projectJSON(f, project.id)
        #expect(!json.contains("userSettings"))
    }

    @Test func aSharedOnlyWriteLeavesTheFallbackAlone() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let added = try await f.manager.addProject(path: f.repo.path)
        let project = try await f.store.updateProject(added.id) { $0.userSettings = ProjectUserSettings(model: "fallback") }
        let updated = try await f.update(project, .tint, shared: .set(.string("#000001")))
        #expect(updated.userSettings == ProjectUserSettings(model: "fallback"))
        #expect(ManagerFixture.text(f.localFile) == nil)
    }

    // MARK: Agents and events

    @Test(.timeLimit(.minutes(1)))
    func aRunningAgentIsReconciledAfterAModelChange() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await AgentSettingsManagerTests.runTurn(
            f, session: session, extra: ["#control {}", "#control " + FakeLine.settingsResponse(model: "claude-sonnet-5", effort: nil)]
        )
        let project = try #require(await f.store.project(session.projectID))
        _ = try await f.update(project, .model, user: .set(.string("sonnet")))
        #expect(AgentSettingsManagerTests.changeRequests(f.fake) == ["set_model sonnet", "get_settings"])
        #expect(await f.store.session(session.id)?.agents[0].effective?.model == "claude-sonnet-5")
        await f.agents.stop([session.agents[0].id])
    }

    /// Approving the trust applies the shared gated `agent.permissionMode` to a running agent; revoking it reverts.
    @Test(.timeLimit(.minutes(1)))
    func aRunningAgentFollowsTheTrust() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try GitFixture.write(#"{"agent": {"permissionMode": "plan"}}"#, to: ".percolator.json", in: f.repo)
        let session = try await f.rootSession()
        let id = session.agents[0].id
        // The live switch (`set_permission_mode`, maybe a `get_settings` after it): the fake answers each.
        let settings = "#control " + FakeLine.settingsResponse(model: "claude-test", effort: nil)
        try await AgentSettingsManagerTests.runTurn(f, session: session, extra: ["#control {}", settings])
        #expect(await f.store.session(session.id)?.agents[0].effective?.permissionMode == "default")
        func modes() -> [String] { AgentSettingsManagerTests.changeRequests(f.fake).filter { $0.hasPrefix("mode ") } }
        let project = try #require(await f.store.project(session.projectID))
        _ = try await UpdateSettingGuardsTests.approve(f, project)
        #expect(modes() == ["mode plan"])
        #expect(await f.store.session(session.id)?.agents[0].effective?.permissionMode == "plan")
        _ = try await f.manager.setProjectTrust(SetTrustParams(projectID: project.id, hash: nil))
        // A field back to the CLI default has no control request: the process retires once idle, the next launch goes
        // without the flag.
        #expect(modes() == ["mode plan"])
        #expect(await TerminalProbe.eventually { await !f.agents.isProcessRunning(id) })
        #expect(await f.store.session(session.id)?.agents[0].effective?.permissionMode != "plan")
        try await AgentSettingsManagerTests.runTurn(f, session: session)
        let launches = f.fake.launches()
        #expect(launches.count == 2)
        #expect(launches.last?.contains { $0.contains("plan") } == false)
        await f.agents.stop([id])
    }

    @Test func oneUpsertPerChangeAndNoneForANoOp() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        // The first write also excludes the file; do it before listening.
        _ = try await f.update(project, .model, user: .set(.string("opus")))
        var events = f.hub.subscribe().makeAsyncIterator()
        _ = try await f.update(project, .tint, user: .set(.string("#000001")))
        // Same value again: the file doesn't change, nothing is published.
        _ = try await f.update(project, .tint, user: .set(.string("#000001")))
        try await f.store.updateProject(project.id) { $0.name = "marker" }
        var upserts = 0
        while let event = await events.next() {
            guard case .projectUpserted(let upserted) = event.event, upserted.id == project.id else { continue }
            if upserted.name == "marker" { break }
            upserts += 1
        }
        #expect(upserts == 1)
    }
}
