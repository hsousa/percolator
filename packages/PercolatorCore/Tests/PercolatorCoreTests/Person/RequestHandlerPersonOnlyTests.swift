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
            let devices = DeviceStore(file: f.temp.url.appending(path: "remote/devices.json"))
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

    @Test func anUnknownAgentIsLeftToTheHandler() async throws {
        let rig = try await Rig.make()
        #expect(await rig.handler.personOnly(rig.settings(AgentID(host: ManagerFixture.host, local: "nope"), "bypassPermissions")) == nil)
        await rig.teardown()
    }

    @Test func remoteAccessWideningIsThePersons() async throws {
        let rig = try await Rig.make(remote: ResolvedRemote(enabled: false, bind: [], port: 7777, invitationOnly: true))
        let on = await rig.handler.personOnly(.remoteConfigure(RemoteConfigureParams(enabled: true, bind: ["127.0.0.1"])))
        #expect(on == .approvable(summary: "Turn on remote access"))
        #expect(await rig.handler.personOnly(.remoteConfigure(RemoteConfigureParams(enabled: false))) == nil)
        #expect(await rig.handler.personOnly(.remoteConfigure(RemoteConfigureParams(invitationOnly: true))) == nil)
        let open = await rig.handler.personOnly(.remoteConfigure(RemoteConfigureParams(invitationOnly: false)))
        #expect(open == .approvable(summary: "Let devices without an invitation ask to pair"))
        // Invalid params: the handler refuses them, nothing to ask.
        #expect(await rig.handler.personOnly(.remoteConfigure(RemoteConfigureParams(port: 0))) == nil)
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
