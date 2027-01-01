import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `project.settings` (#1382): an agent's own project's settings through its tool connection. Writes go through
/// `project.updateSetting`'s path, but never approve a trust gate; `agent.permissionMode` and a plan/read-only agent's
/// writes are refused; other sessions and non-tool callers are denied.
@Suite(.timeLimit(.minutes(1))) struct ProjectSettingsToolRequestTests {
    struct Rig {
        let f: ManagerFixture
        let handler: RequestHandler
        let project: Project
        let session: Session
        let scope: ToolScope

        static func make(sharedConfig: String? = nil, trackLocal: Bool = false) async throws -> Rig {
            let f = try await ManagerFixture.make()
            if let sharedConfig { try GitFixture.write(sharedConfig, to: ConfigLoader.repositoryFileName, in: f.repo) }
            if trackLocal {
                try GitFixture.write("{}\n", to: ConfigLoader.localFileName, in: f.repo)
            } else {
                try GitFixture.write(".percolator.local.json\n", to: ".gitignore", in: f.repo)
            }
            try await GitFixture.commitAll("setup", in: f.repo)
            let project = try await f.manager.addProject(path: f.repo.path)
            let session = try await f.rootSession(in: project.id, named: "mine")
            let handler = RequestHandler(
                manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
            let scope = ToolScope(sessionID: session.id, agentID: try #require(session.agents.first?.id))
            return Rig(f: f, handler: handler, project: project, session: session, scope: scope)
        }

        func send(
            _ changes: [ProjectSettingKey: SettingChange]? = nil, shared: Bool? = nil, session: SessionID? = nil, asTool: Bool = true
        ) async -> Response {
            let request = Request.projectSettings(ProjectSettingsParams(sessionID: session ?? self.session.id, changes: changes, shared: shared))
            return await handler.handle(request, connection: UUID(), isRemote: false, scope: asTool ? scope : nil)
        }

        func stored() async throws -> Project { try #require(await f.store.project(project.id)) }
    }

    private struct Unexpected: Error { let response: Response }

    private func project(_ response: Response) throws -> Project {
        guard case .project(let project) = response else { throw Unexpected(response: response) }
        return project
    }

    private func failure(_ response: Response) -> ProtocolError? {
        if case .failure(let error) = response { return error }
        return nil
    }

    // MARK: Reads

    @Test func aReadAnswersTheProjectWithItsSettingsAndWritesNothing() async throws {
        let rig = try await Rig.make(sharedConfig: #"{"worktrees": {"setup": {"wait": true}}}"#)
        defer { rig.f.temp.remove() }
        let answered = try project(await rig.send())
        #expect(answered.id == rig.project.id)
        #expect(answered.settings?[.setupWait] == ProjectSettingEntry(shared: .bool(true), inherited: .bool(false)))
        #expect(ManagerFixture.text(rig.f.localFile) == nil)
        #expect(try project(await rig.send([:])).id == rig.project.id)
    }

    // MARK: Writes

    @Test func writesGoToTheUserLayerByDefaultAndSharedOnRequest() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let user = try project(await rig.send([.setupWait: .set(.bool(true)), .setupCopy: .set(.strings([" .env "]))]))
        #expect(user.settings?[.setupWait].user == .bool(true))
        #expect(user.settings?[.setupCopy].user == .strings([".env"]))
        let shared = try project(await rig.send([.tint: .set(.string("#00ff00")), .idleCompaction: .set(.bool(true))], shared: true))
        #expect(shared.settings?[.tint].shared == .string("#00FF00"))
        #expect(shared.settings?[.idleCompaction].shared == .bool(true))
        #expect(ManagerFixture.text(rig.f.repo.appending(path: ConfigLoader.repositoryFileName))?.contains("#00FF00") == true)
        let unset = try project(await rig.send([.setupWait: .remove]))
        #expect(unset.settings?[.setupWait].user == nil)
    }

    @Test func oneRefusedChangeWritesNone() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let response = await rig.send([.setupWait: .set(.bool(true)), .setupCopy: .set(.strings(["../secrets"]))])
        #expect(failure(response)?.code == .invalidRequest)
        #expect(failure(response)?.message.contains("../secrets") == true)
        #expect(ManagerFixture.text(rig.f.localFile) == nil)
        #expect(try await rig.stored().settings?[.setupWait].user == nil)
    }

    /// #1730: both scopes, `[]` over shared rules, clearing; no trust gate (ADR 0017).
    @Test func cleanupRulesAreSetAndClearedInBothScopes() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let shared = ProjectSettingValue.rules([DisposableRule(glob: "out/*", keep: 5)])
        let mine = ProjectSettingValue.rules([DisposableRule(glob: "tmp/*", keep: 0, olderThanDays: 2)])
        let none = ProjectSettingValue.disposableRules([])
        #expect(try project(await rig.send()).settings?[.disposable] == ProjectSettingEntry(inherited: none))
        #expect(try project(await rig.send([.disposable: .set(shared)], shared: true)).settings?[.disposable]
            == ProjectSettingEntry(shared: shared, inherited: none))
        #expect(try project(await rig.send([.disposable: .set(mine)])).settings?[.disposable]
            == ProjectSettingEntry(user: mine, shared: shared, inherited: none))
        #expect(await rig.f.manager.configs.config(for: try await rig.stored()).disposable == mine.rulesValue)
        #expect(try project(await rig.send([.disposable: .set(none)])).settings?[.disposable].effective == none)
        #expect(await rig.f.manager.configs.config(for: try await rig.stored()).disposable.isEmpty)
        #expect(try project(await rig.send([.disposable: .remove])).settings?[.disposable].effective == shared)
        #expect(try project(await rig.send([.disposable: .remove], shared: true)).settings?[.disposable] == ProjectSettingEntry(inherited: none))
        let stored = try await rig.stored()
        #expect(stored.trustedConfigHash == nil && stored.trustedLocalHash == nil)
    }

    @Test func anInvalidCleanupRuleRefusesTheWholeWriteWithItsReason() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        for (value, reason) in [
            (ProjectSettingValue.rules([DisposableRule(glob: "ok/*", keep: 1), DisposableRule(glob: "../up", keep: 1)]), #"rule 2 "../up" climbs out with "..""#),
            (.rules([DisposableRule(glob: "all/*")]), #"rule 1 "all/*" needs keep or olderThanDays"#),
            (.rules([DisposableRule(glob: "all/*", keep: 0)]), #"rule 1 "all/*" would delete every match (needs keep >= 1 or olderThanDays >= 1)"#),
            (.rules(Array(repeating: DisposableRule(glob: "a", keep: 1), count: 33)), "takes at most 32 rules, not 33"),
        ] {
            let error = failure(await rig.send([.setupWait: .set(.bool(true)), .disposable: .set(value)]))
            #expect(error?.code == .invalidRequest && error?.message == "disk.disposable: \(reason)")
        }
        #expect(failure(await rig.send([.disposable: .set(.strings(["a/*"]))]))?.code == .invalidRequest)
        #expect(ManagerFixture.text(rig.f.localFile) == nil)
    }

    // MARK: Trust

    @Test func anAgentsCommandStaysWithheldInTheUntrackedLocalFile() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let answered = try project(await rig.send([.setupCommand: .set(.string("make deps"))]))
        #expect(answered.settings?[.setupCommand] == ProjectSettingEntry(user: .string("make deps"), userApplied: false))
        #expect(try await rig.stored().trustedLocalHash == nil)
        let config = await rig.f.manager.configs.config(for: try await rig.stored())
        #expect(config.worktreeSetup.command == nil && config.worktreeSetup.withheldCommand)
    }

    @Test func anAgentsCommandStaysWithheldInTheTrackedLocalFile() async throws {
        let rig = try await Rig.make(trackLocal: true)
        defer { rig.f.temp.remove() }
        let answered = try project(await rig.send([.teardownCommand: .set(.string("make clean"))]))
        #expect(answered.settings?[.teardownCommand] == ProjectSettingEntry(user: .string("make clean"), userApplied: false))
        #expect(try await rig.stored().trustedConfigHash == nil)
    }

    @Test func anAgentsSharedCommandIsRefusedWhereItWouldPauseWhatThePersonTrusted() async throws {
        let rig = try await Rig.make(sharedConfig: #"{"worktrees": {"teardown": {"command": "make clean"}}}"#)
        defer { rig.f.temp.remove() }
        let hash = try await rig.f.manager.projectTrust(ProjectTrustTarget(projectID: rig.project.id)).hash
        let trusted = try await rig.f.manager.setProjectTrust(SetTrustParams(projectID: rig.project.id, hash: hash))
        let response = await rig.send([.setupCommand: .set(.string("make deps"))], shared: true)
        #expect(failure(response)?.code == .personRequired)
        #expect(failure(response)?.message == "Setting worktrees.setup.command in .percolator.json would pause what the person already "
            + "trusted there (worktrees.teardown.command) until they trust the file again: ask them to set it in the project's Settings")
        #expect(try await rig.stored().trustedConfigHash == trusted.trustedConfigHash)
        #expect(await rig.f.manager.configs.config(for: try await rig.stored()).worktreeSetup.teardownCommand == "make clean")
        // Setting the trusted value again changes nothing, so it passes; the answer never carries the trust pin.
        let same = try project(await rig.send([.teardownCommand: .set(.string("make clean"))], shared: true))
        #expect(same.trustedConfigHash == nil && same.settings?[.teardownCommand] == ProjectSettingEntry(shared: .string("make clean")))
        #expect(try await rig.stored().trustedConfigHash == trusted.trustedConfigHash)
    }

    /// #1382 review: the person's trusted mode in the local file would stop applying (and running agents would get the
    /// looser global one) if an agent's command broke that file's pin.
    @Test func anAgentCantPauseThePermissionModeThePersonTrusted() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let pinned = try await rig.f.manager.updateProjectSetting(
            UpdateProjectSettingParams(projectID: rig.project.id, key: .permissionMode, user: .set(.string("default"))))
        #expect(pinned.trustedLocalHash != nil)
        let response = await rig.send([.teardownCommand: .set(.string("rm -rf build"))])
        #expect(failure(response)?.code == .personRequired)
        #expect(failure(response)?.message.contains("(agent.permissionMode)") == true)
        let stored = try await rig.stored()
        #expect(stored.trustedLocalHash == pinned.trustedLocalHash)
        #expect(await rig.f.manager.configs.config(for: stored).permissionMode == "default")
        // Non-gated keys still go through.
        #expect(try project(await rig.send([.setupWait: .set(.bool(true))])).settings?[.setupWait].user == .bool(true))
    }

    @Test func aFallbackModeWaitingToBeFlushedBlocksAnAgentsCommand() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try await rig.f.store.updateProject(rig.project.id) { $0.userSettings = ProjectUserSettings(permissionMode: "default") }
        let response = await rig.send([.setupCommand: .set(.string("make"))])
        #expect(failure(response)?.code == .personRequired)
        #expect(ManagerFixture.text(rig.f.localFile) == nil)
    }

    @Test func anAgentRemovingACommandKeepsTheRestApproved() async throws {
        let rig = try await Rig.make(sharedConfig: #"{"worktrees": {"setup": {"command": "make deps"}, "teardown": {"command": "make clean"}}}"#)
        defer { rig.f.temp.remove() }
        let hash = try await rig.f.manager.projectTrust(ProjectTrustTarget(projectID: rig.project.id)).hash
        _ = try await rig.f.manager.setProjectTrust(SetTrustParams(projectID: rig.project.id, hash: hash))
        let answered = try project(await rig.send([.setupCommand: .remove], shared: true))
        #expect(answered.settings?.entries[.setupCommand] == nil)
        #expect(answered.settings?[.teardownCommand] == ProjectSettingEntry(shared: .string("make clean")))
        #expect(await rig.f.manager.configs.config(for: try await rig.stored()).worktreeSetup.teardownCommand == "make clean")
    }

    // MARK: Refusals

    @Test func thePermissionModeIsThePersons() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let response = await rig.send([.permissionMode: .set(.string("plan")), .setupWait: .set(.bool(true))])
        #expect(failure(response)?.code == .personRequired)
        #expect(ManagerFixture.text(rig.f.localFile) == nil)
    }

    @Test func aPlanModeAgentReadsButNeverWrites() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        _ = try await rig.f.manager.updateProjectSetting(
            UpdateProjectSettingParams(projectID: rig.project.id, key: .permissionMode, user: .set(.string("plan"))))
        let response = await rig.send([.setupWait: .set(.bool(true))])
        #expect(failure(response)?.code == .permissionDenied)
        #expect(try await rig.stored().settings?[.setupWait].user == nil)
        #expect(try project(await rig.send()).id == rig.project.id)
    }

    @Test func aNonGitProjectRefusesSharedAndGitOnlyWritesButTakesTheRest() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let folder = rig.f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let plain = try await rig.f.manager.addProject(path: folder.path)
        let session = try await rig.f.rootSession(in: plain.id, named: "plain")
        let scope = ToolScope(sessionID: session.id, agentID: try #require(session.agents.first?.id))
        func send(_ changes: [ProjectSettingKey: SettingChange], shared: Bool? = nil) async -> Response {
            await rig.handler.handle(
                .projectSettings(ProjectSettingsParams(sessionID: session.id, changes: changes, shared: shared)),
                connection: UUID(), isRemote: false, scope: scope)
        }
        #expect(failure(await send([.tint: .remove], shared: true))?.message == "Plain isn't a git repository, so it has no shared settings")
        #expect(failure(await send([.tint: .set(.string("#00FF00")), .setupWait: .set(.bool(true))]))?.message
            == "Plain isn't a git repository, so it has no worktrees to set up")
        #expect(await rig.f.store.project(plain.id)?.userSettings == nil)
        let written = try project(await send([.tint: .set(.string("#00ff00"))]))
        #expect(written.userSettings == nil, "a tool's answer carries the settings, not the stored record")
        #expect(written.settings?[.tint].user == .string("#00FF00"))
        #expect(await rig.f.store.project(plain.id)?.userSettings?.tint == "#00FF00")
    }

    @Test func anUnknownSessionIsNotFound() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        await #expect { _ = try await rig.f.manager.agentProjectSettings(
            session: SessionID(host: ManagerFixture.host, local: "ghost"), changes: [:], shared: false) } throws: {
            ($0 as? ProtocolError)?.code == .notFound
        }
    }

    @Test func anotherSessionAndNonToolCallersAreDenied() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let other = try await rig.f.rootSession(in: rig.project.id, named: "other")
        #expect(failure(await rig.send(session: other.id))?.code == .invalidRequest)
        #expect(failure(await rig.send([.setupWait: .set(.bool(true))], asTool: false))?.code == .invalidRequest)
        #expect(try await rig.stored().settings?[.setupWait].user == nil)
    }
}
