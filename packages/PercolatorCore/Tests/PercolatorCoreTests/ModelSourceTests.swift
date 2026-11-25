import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorCore

/// Which layer a refused model came from (#814), in `AgentSettings.resolved` order.
@Suite(.timeLimit(.minutes(1))) struct ModelSourceTests {
    /// `agent.model` merged as the loader does (User over Shared over global), plus Claude's host default.
    private func config(global: String? = nil, shared: String? = nil, user: String? = nil, host: String? = nil) -> ResolvedConfig {
        var config = ResolvedConfig(PercolatorConfig())
        config.agentModel = user ?? shared ?? global
        if let host { config.hostAgentDefaults = [.claude: AgentSettings(model: host)] }
        return config
    }

    private func problem(
        agent: String? = nil, global: String? = nil, shared: String? = nil, user: String? = nil, host: String? = nil
    ) -> AgentModelProblem {
        ModelSourceLayers(agent: agent.map { AgentSettings(model: $0) }, global: global, shared: shared, user: user)
            .problem(config: config(global: global, shared: shared, user: user, host: host), provider: nil)
    }

    @Test func theAgentsPickWinsOverEveryLayer() {
        #expect(problem(agent: "a", global: "g", shared: "s", user: "u", host: "h") == AgentModelProblem(model: "a", source: .agent))
    }

    @Test func theUserLayerWinsOverSharedAndGlobal() {
        #expect(problem(global: "g", shared: "s", user: "u", host: "h") == AgentModelProblem(model: "u", source: .projectUser))
    }

    @Test func theSharedLayerWinsOverGlobal() {
        #expect(problem(global: "g", shared: "s", host: "h") == AgentModelProblem(model: "s", source: .projectShared))
    }

    @Test func theGlobalAgentModelWinsOverTheHostDefault() {
        #expect(problem(global: "g", host: "h") == AgentModelProblem(model: "g", source: .globalAgent))
    }

    @Test func theHostDefaultIsUsedWhenNoLayerSetsOne() {
        #expect(problem(host: "h") == AgentModelProblem(model: "h", source: .host))
    }

    @Test func nothingSetIsTheCLIDefault() {
        #expect(problem() == AgentModelProblem(model: nil, source: .cliDefault))
    }

    @Test func anAgentPickOfTheSameModelAsALayerIsTheAgents() {
        #expect(problem(agent: "u", user: "u") == AgentModelProblem(model: "u", source: .agent))
    }

    @Test func aProblemHoldsOnlyWhileTheAgentResolvesToItsModel() {
        let named = AgentModelProblem(model: "m", source: .projectUser)
        #expect(named.holds(forResolvedModel: "m"))
        #expect(!named.holds(forResolvedModel: "other"))
        #expect(!named.holds(forResolvedModel: nil))
        let cli = AgentModelProblem(model: "claude-cli-default", source: .cliDefault)
        #expect(cli.holds(forResolvedModel: nil))
        #expect(!cli.holds(forResolvedModel: "picked"))
    }
}
