import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `RequestHandler.personOnly`: the loosening direction from current state (ADR 0005, #490); tightening stays open.
@Suite(.timeLimit(.minutes(1))) struct RequestHandlerPersonOnlyTests {
    struct Rig {
        let f: ManagerFixture
        let remote: RemoteService
        let handler: RequestHandler

        static func make(remote current: ResolvedRemote? = nil) async throws -> Rig {
            let f = try await ManagerFixture.make()
            let devices = DeviceStore(database: f.database)
            await devices.load()
            let remote = RemoteService(hostKey: nil, devices: devices, state: f.store, current: current)
            let handler = RequestHandler(
                manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, remote: remote, hostID: ManagerFixture.host, gate: .test
            )
            return Rig(f: f, remote: remote, handler: handler)
        }

        func teardown() async {
            await remote.shutdown()
            await f.terminals.shutdown()
            f.temp.remove()
        }

        func settings(_ agent: AgentID, _ mode: String?) -> Request {
            .agentSetSettings(SetAgentSettingsParams(agentID: agent, settings: AgentSettings(permissionMode: mode)))
        }
    }

    static func isApprovable(_ kind: PersonOnly?) -> Bool {
        if case .approvable = kind { true } else { false }
    }

    @Test func trustingIsThePersonsRevokingIsOpen() async throws {
        let rig = try await Rig.make()
        let session = try await rig.f.rootSession()
        let name = try #require(await rig.f.store.project(session.projectID)?.name)
        let trust = await rig.handler.personOnly(.projectSetTrust(SetTrustParams(projectID: session.projectID, hash: "abc")))
        #expect(trust == .approvable(summary: "Trust the commands “\(name)” commits"))
        #expect(await rig.handler.personOnly(.projectSetTrust(SetTrustParams(projectID: session.projectID, hash: nil))) == nil)
        await rig.teardown()
    }

    @Test func aProjectsDefaultPermissionModeIsThePersonsOtherSettingsAreOpen() async throws {
        let rig = try await Rig.make()
        let session = try await rig.f.rootSession()
        let mode = await rig.handler.personOnly(.projectUpdateSetting(UpdateProjectSettingParams(
            projectID: session.projectID, key: .permissionMode, user: .set(.string("plan"))
        )))
        #expect(Self.isApprovable(mode))
        // #1598: how and when work lands; adopting, removing and sharing too.
        let name = try #require(await rig.f.store.project(session.projectID)?.name)
        for key in [ProjectSettingKey.landingMethod, .landingWhen] {
            let landing = await rig.handler.personOnly(.projectUpdateSetting(UpdateProjectSettingParams(
                projectID: session.projectID, key: key, user: .remove)))
            #expect(landing == .approvable(summary: "Change how work in “\(name)” lands"))
        }
        let model = await rig.handler.personOnly(.projectUpdateSetting(UpdateProjectSettingParams(
            projectID: session.projectID, key: .model, user: .set(.string("opus"))
        )))
        #expect(model == nil)
        await rig.teardown()
    }

    @Test func anAgentsLooserModeIsThePersonsATighterOneIsOpen() async throws {
        let rig = try await Rig.make()
        let session = try await rig.f.rootSession(named: "Work")
        let agent = try #require(session.agents.first?.id)
        let bypass = await rig.handler.personOnly(rig.settings(agent, "bypassPermissions"))
        #expect(bypass == .approvable(summary: "Change the permission mode of an agent in “Work” to bypassPermissions"))
        #expect(await rig.handler.personOnly(rig.settings(agent, "plan")) == nil)
        #expect(await rig.handler.personOnly(.agentSetSettings(SetAgentSettingsParams(agentID: agent, settings: AgentSettings(model: "opus")))) == nil)
        // From bypass, anything else tightens, clearing included.
        _ = try await rig.f.manager.setAgentSettings(SetAgentSettingsParams(agentID: agent, settings: AgentSettings(permissionMode: "bypassPermissions")))
        #expect(await rig.handler.personOnly(rig.settings(agent, "acceptEdits")) == nil)
        #expect(await rig.handler.personOnly(.agentSetSettings(SetAgentSettingsParams(agentID: agent, settings: AgentSettings()))) == nil)
        await rig.teardown()
    }

    /// Clearing an agent's own strict mode falls back to the project's looser default: that loosens.
    @Test func clearingAnOverrideCanLoosen() async throws {
        let rig = try await Rig.make()
        let session = try await rig.f.rootSession()
        let agent = try #require(session.agents.first?.id)
        _ = try await rig.f.manager.updateProjectSetting(UpdateProjectSettingParams(
            projectID: session.projectID, key: .permissionMode, user: .set(.string("bypassPermissions"))
        ))
        _ = try await rig.f.manager.setAgentSettings(SetAgentSettingsParams(agentID: agent, settings: AgentSettings(permissionMode: "plan")))
        let cleared = await rig.handler.personOnly(.agentSetSettings(SetAgentSettingsParams(agentID: agent, settings: AgentSettings())))
        #expect(cleared == .approvable(summary: "Change the permission mode of an agent in “main” to bypassPermissions"))
        await rig.teardown()
    }

    /// #530: a provider switch drops the agent's own settings; a strict pin over a looser project default loosens.
    @Test func switchingProviderAwayFromAStricterPinIsThePersons() async throws {
        let rig = try await Rig.make()
        let session = try await rig.f.rootSession()
        let agent = try #require(session.agents.first?.id)
        let toCodex = Request.agentSetProvider(AgentSetProviderParams(agentID: agent, provider: .codex))
        // No pin: the project default stays the mode, nothing loosens.
        #expect(await rig.handler.personOnly(toCodex) == nil)
        _ = try await rig.f.manager.updateProjectSetting(UpdateProjectSettingParams(
            projectID: session.projectID, key: .permissionMode, user: .set(.string("bypassPermissions"))
        ))
        _ = try await rig.f.manager.setAgentSettings(SetAgentSettingsParams(agentID: agent, settings: AgentSettings(permissionMode: "plan")))
        // Codex refuses Claude's `bypassPermissions`, so the agent lands on Codex's own default: still looser than plan.
        #expect(await rig.handler.personOnly(toCodex) == .approvable(summary: "Change the permission mode of an agent in “main”"))
        // The same provider is the handler's no-op: nothing changes, nothing to ask.
        let same = try #require(await rig.f.store.session(session.id)?.agents.first?.resolvedProvider)
        #expect(await rig.handler.personOnly(.agentSetProvider(AgentSetProviderParams(agentID: agent, provider: same))) == nil)
        // A pin looser than the default: dropping it tightens.
        _ = try await rig.f.manager.updateProjectSetting(UpdateProjectSettingParams(
            projectID: session.projectID, key: .permissionMode, user: .set(.string("plan"))
        ))
        _ = try await rig.f.manager.setAgentSettings(SetAgentSettingsParams(agentID: agent, settings: AgentSettings(permissionMode: "bypassPermissions")))
        #expect(await rig.handler.personOnly(toCodex) == nil)
        await rig.teardown()
    }

    /// #866: a session created with its own mode is judged like a pick on its new agent: against what that agent would
    /// resolve to without it (the project's layers and the requested provider included).
    @Test func aCreatesLooserModeIsThePersonsATighterOneIsOpen() async throws {
        let rig = try await Rig.make()
        let project = try await rig.f.manager.addProject(path: rig.f.repo.path)
        func create(_ settings: AgentSettings?, provider: ProviderID? = nil) -> Request {
            .sessionCreate(SessionCreateParams(projectID: project.id, name: "", workspace: .root, prompt: "p", provider: provider, settings: settings))
        }
        let bypass = await rig.handler.personOnly(create(AgentSettings(permissionMode: "bypassPermissions")))
        #expect(bypass == .approvable(summary: "Create a session in “\(project.name)” with the permission mode bypassPermissions"))
        #expect(await rig.handler.personOnly(create(AgentSettings(permissionMode: "plan"))) == nil)
        #expect(await rig.handler.personOnly(create(AgentSettings(model: "opus"))) == nil)
        #expect(await rig.handler.personOnly(create(nil)) == nil)
        // The project's default is already that loose: nothing loosens.
        _ = try await rig.f.manager.updateProjectSetting(UpdateProjectSettingParams(
            projectID: project.id, key: .permissionMode, user: .set(.string("bypassPermissions"))
        ))
        #expect(await rig.handler.personOnly(create(AgentSettings(permissionMode: "bypassPermissions"))) == nil)
        // An unknown project is the handler's to refuse.
        let ghost = SessionCreateParams(
            projectID: ProjectID(host: ManagerFixture.host, local: "nope"), name: "n", workspace: nil, settings: AgentSettings(permissionMode: "auto"))
        #expect(await rig.handler.personOnly(.sessionCreate(ghost)) == nil)
        // Stateless, it fails closed for any mode.
        #expect(Self.isApprovable(PersonOnly.candidate(create(AgentSettings(permissionMode: "plan")))))
        #expect(PersonOnly.candidate(create(AgentSettings(model: "opus"))) == nil)
        await rig.teardown()
    }

    /// #1454: an agent added with its own mode is judged like a new session's.
    @Test func anAddedAgentsLooserModeIsThePersons() async throws {
        let rig = try await Rig.make()
        let session = try await rig.f.rootSession()
        func add(_ mode: String?) -> Request {
            .agentCreate(AgentCreateParams(sessionID: session.id, prompt: "p", settings: mode.map { AgentSettings(permissionMode: $0) }))
        }
        #expect(await rig.handler.personOnly(add("bypassPermissions"))
            == .approvable(summary: "Add an agent to “main” with the permission mode bypassPermissions"))
        #expect(await rig.handler.personOnly(add("plan")) == nil)
        #expect(await rig.handler.personOnly(add(nil)) == nil)
        #expect(Self.isApprovable(PersonOnly.candidate(add("plan"))))
        await rig.teardown()
    }

    @Test func anUnknownAgentIsLeftToTheHandler() async throws {
        let rig = try await Rig.make()
        #expect(await rig.handler.personOnly(rig.settings(AgentID(host: ManagerFixture.host, local: "nope"), "bypassPermissions")) == nil)
        let unknown = AgentSetProviderParams(agentID: AgentID(host: ManagerFixture.host, local: "nope"), provider: .codex)
        #expect(await rig.handler.personOnly(.agentSetProvider(unknown)) == nil)
        await rig.teardown()
    }

    @Test func remoteAccessWideningIsThePersons() async throws {
        let rig = try await Rig.make(remote: ResolvedRemote(enabled: false, bind: [], port: 7777, invitationOnly: true))
        let on = await rig.handler.personOnly(.remoteConfigure(RemoteConfigureParams(enabled: true, bind: ["127.0.0.1"])))
        #expect(on == .approvable(summary: "Turn on remote access on 127.0.0.1 port 7777"))
        let moved = await rig.handler.personOnly(.remoteConfigure(RemoteConfigureParams(enabled: true, bind: ["127.0.0.1"], port: 8000)))
        #expect(moved == .approvable(summary: "Turn on remote access on 127.0.0.1 port 8000"))
        #expect(await rig.handler.personOnly(.remoteConfigure(RemoteConfigureParams(enabled: false))) == nil)
        #expect(await rig.handler.personOnly(.remoteConfigure(RemoteConfigureParams(invitationOnly: true))) == nil)
        let open = await rig.handler.personOnly(.remoteConfigure(RemoteConfigureParams(invitationOnly: false)))
        #expect(open == .approvable(summary: "Let devices without an invitation ask to pair"))
        // Invalid params: the handler refuses them, nothing to ask.
        #expect(await rig.handler.personOnly(.remoteConfigure(RemoteConfigureParams(port: 0))) == nil)
        await rig.teardown()
    }

    @Test func approvingAPairingNamesTheDeviceAndItsCode() async throws {
        let rig = try await Rig.make()
        let (info, _) = try await rig.remote.pairing.request(
            deviceName: "Hugo's\u{202E} iPhone", key: Data(repeating: 1, count: 32), handshakeHash: Data(count: 32)
        )
        let name = PersonOnly.quoted(info.deviceName ?? "", or: "a new device")
        #expect(name == "“Hugo's iPhone”")
        #expect(await rig.handler.personOnly(.pairingApprove(id: info.id))
            == .approvable(summary: "Pair \(name) with this Mac (code \(info.code))"))
        // Another id: not the pending pairing, so nothing of it is shown.
        #expect(await rig.handler.personOnly(.pairingApprove(id: "other")) == .approvable(summary: "Pair a new device with this Mac"))
        await rig.teardown()
    }

    @Test func aNamelessPairingSaysANewDevice() async throws {
        let rig = try await Rig.make()
        let (info, _) = try await rig.remote.pairing.request(deviceName: nil, key: Data(repeating: 1, count: 32), handshakeHash: Data(count: 32))
        #expect(await rig.handler.personOnly(.pairingApprove(id: info.id))
            == .approvable(summary: "Pair a new device with this Mac (code \(info.code))"))
        await rig.teardown()
    }

    @Test func aHostSettingSaysItsValue() async throws {
        let rig = try await Rig.make()
        let set = Request.hostSetSetting(HostSettingParams(key: HostSettingKey.binaryPath(.claude), value: .string("~/bin/claude")))
        #expect(await rig.handler.personOnly(set) == .approvable(summary: "Change the host setting claude.binaryPath to “~/bin/claude”"))
        await rig.teardown()
    }

    @Test func theRestFollowsTheCandidateList() async throws {
        let rig = try await Rig.make()
        #expect(Self.isApprovable(await rig.handler.personOnly(.pairingApprove(id: "d"))))
        #expect(Self.isApprovable(await rig.handler.personOnly(.invitationCreate)))
        #expect(await rig.handler.personOnly(.personApprovalAnswer(PersonApprovalAnswerParams(id: "x", allow: true))) == .answer)
        #expect(await rig.handler.personOnly(.accountList) == nil)
        await rig.teardown()
    }
}
