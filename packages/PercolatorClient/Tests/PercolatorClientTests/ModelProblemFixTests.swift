import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorClient

/// Fixing a refused model (#814) writes only the layer it came from.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ModelProblemFixTests {
    private let project = ProjectID(host: Fixtures.host, local: "p")

    private func agent(settings: AgentSettings? = AgentSettings(model: "old", effort: "high"), provider: ProviderID? = nil) -> Agent {
        Agent(id: AgentID(host: Fixtures.host, local: "a"), conversationID: nil, previousConversationIDs: [], settings: settings, provider: provider)
    }

    private func fixes(
        _ action: ModelProblemFix.Action, _ source: AgentModelProblem.Source, agent: Agent? = nil, projectProvider: ProviderID? = .claude
    ) -> [ModelProblemFix]? {
        ModelProblemFix.write(
            action, for: AgentModelProblem(model: "old", source: source), agent: agent ?? self.agent(), project: project,
            projectProvider: projectProvider)
    }

    /// The one write, for sources that take one.
    private func fix(_ action: ModelProblemFix.Action, _ source: AgentModelProblem.Source, agent: Agent? = nil) -> ModelProblemFix? {
        guard let all = fixes(action, source, agent: agent) else { return nil }
        #expect(all.count == 1)
        return all.first
    }

    @Test func theAgentsPickIsReplacedOrClearedKeepingItsOtherPicks() {
        let id = agent().id
        #expect(fix(.pick("new"), .agent) == .agent(id, AgentSettings(model: "new", effort: "high")))
        #expect(fix(.useDefault, .agent) == .agent(id, AgentSettings(effort: "high")))
        #expect(fix(.pick("new"), .agent, agent: agent(settings: nil)) == .agent(id, AgentSettings(model: "new")))
    }

    @Test func theProjectsUserLayerIsSetOrRemoved() {
        #expect(fix(.pick("new"), .projectUser) == .project(project, SettingWrite(key: .model, user: .set(.string("new")))))
        #expect(fix(.useDefault, .projectUser) == .project(project, SettingWrite(key: .model, user: .remove)))
    }

    @Test func aSharedValueIsOverriddenInUserNeverWrittenAndHasNoDefault() {
        let write = fix(.pick("new"), .projectShared)
        #expect(write == .project(project, SettingWrite(key: .model, user: .set(.string("new")))))
        if case let .project(_, setting)? = write { #expect(setting.shared == nil) }
        #expect(fix(.useDefault, .projectShared) == nil)
    }

    /// `agent.model` applies to every provider: a pick moves to the provider's own host default instead.
    @Test func theGlobalAgentModelIsRemovedAndAPickGoesToTheProvidersHostDefault() {
        #expect(fixes(.pick("new"), .globalAgent) == [.host(key: "agent.model", value: .unset), .host(key: "claude.model", value: .string("new"))])
        #expect(fixes(.useDefault, .globalAgent) == [.host(key: "agent.model", value: .unset)])
    }

    /// The project's `agent.model` serves its default provider: another provider's agent picks for itself.
    @Test func aProjectPickForAnotherProvidersAgentGoesToTheAgent() {
        let codex = agent(provider: .codex)
        #expect(fixes(.pick("new"), .projectUser, agent: codex) == [.agent(codex.id, AgentSettings(model: "new", effort: "high"))])
        #expect(fixes(.pick("new"), .projectShared, agent: codex) == [.agent(codex.id, AgentSettings(model: "new", effort: "high"))])
        #expect(fixes(.useDefault, .projectUser, agent: codex) == [.project(project, SettingWrite(key: .model, user: .remove))])
        #expect(fixes(.pick("new"), .projectUser, agent: codex, projectProvider: nil)
            == [.project(project, SettingWrite(key: .model, user: .set(.string("new"))))])
    }

    @Test func theProvidersHostDefaultIsSetOrUnset() {
        #expect(fix(.pick("new"), .host) == .host(key: "claude.model", value: .string("new")))
        #expect(fix(.useDefault, .host) == .host(key: "claude.model", value: .unset))
        #expect(fix(.pick("new"), .host, agent: agent(provider: .codex)) == .host(key: "codex.model", value: .string("new")))
    }

    @Test func theCLIDefaultIsReplacedByAHostDefaultAndHasNoDefault() {
        #expect(fix(.pick("new"), .cliDefault) == .host(key: "claude.model", value: .string("new")))
        #expect(fix(.useDefault, .cliDefault) == nil)
    }

    @Test func anUnknownSourceOnlyPicksForTheAgent() {
        #expect(fix(.pick("new"), .unknown) == .agent(agent().id, AgentSettings(model: "new", effort: "high")))
        #expect(fix(.useDefault, .unknown) == nil)
    }

    @Test func applySendsEachWriteAsItsOneRequest() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let agentAnswer = session.agents[0]
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [session])) { request in
            switch request {
            case .agentSetSettings: .agent(agentAnswer)
            case .projectUpdateSetting: .project(project)
            default: .accepted
            }
        }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }

        try await store.apply([
            .agent(agentAnswer.id, AgentSettings(model: "new")), .project(project.id, SettingWrite(key: .model, user: .remove)),
            .host(key: "claude.model", value: .unset),
        ])
        #expect(link.intents == [
            .agentSetSettings(SetAgentSettingsParams(agentID: agentAnswer.id, settings: AgentSettings(model: "new"))),
            .projectUpdateSetting(UpdateProjectSettingParams(projectID: project.id, key: .model, user: .remove)),
            .hostSetSetting(HostSettingParams(key: "claude.model", value: .unset)),
        ])
        await store.stop()
    }
}
