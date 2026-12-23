import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The refused-model banner's wording and the status bar chip's note (#814).
@Suite(.timeLimit(.minutes(1))) struct ModelProblemBannerModelTests {
    private func banner(_ model: String?, _ source: AgentModelProblem.Source) -> ModelProblemBannerModel {
        ModelProblemBannerModel(problem: AgentModelProblem(model: model, source: source), providerName: "Claude")
    }

    @Test func theTitleNamesTheModelOrTheCLIDefault() {
        #expect(banner("claude-old", .host).title == "Claude can't use the model claude-old")
        #expect(banner(nil, .cliDefault).title == "Claude can't use its default model")
    }

    @Test func eachSourceSaysWhereTheModelCameFromAndWhereAPickGoes() {
        let all: [AgentModelProblem.Source] = [.agent, .projectUser, .projectShared, .globalAgent, .host, .cliDefault, .unknown]
        let details = all.map { banner("m", $0).detail }
        #expect(Set(details).count == all.count)
        #expect(banner("m", .projectShared).detail.contains(".percolator.local.json"))
        #expect(banner("m", .globalAgent).detail.contains("agent.model"))
    }

    @Test func useDefaultShowsOnlyWhereThereIsADefaultToGoBackTo() {
        #expect(banner("m", .agent).useDefaultTitle == "Use the default")
        #expect(banner("m", .projectUser).useDefaultTitle == "Reset the project default")
        #expect(banner("m", .globalAgent).useDefaultTitle == "Remove agent.model")
        #expect(banner("m", .host).useDefaultTitle == "Reset this Mac's default")
        for source: AgentModelProblem.Source in [.projectShared, .cliDefault, .unknown] {
            #expect(banner("m", source).useDefaultTitle == nil)
        }
    }

    @Test func theBannerWaitsForTheTurnAndGivesWayToALimit() {
        let problem = AgentModelProblem(model: "m", source: .agent)
        #expect(ModelProblemBannerModel.bannerProblem(for: AgentActivity(modelProblem: problem)) == problem)
        #expect(ModelProblemBannerModel.bannerProblem(for: AgentActivity(isTurnActive: true, modelProblem: problem)) == nil)
        #expect(ModelProblemBannerModel.bannerProblem(for: AgentActivity(limit: AgentLimit(kind: .session), modelProblem: problem)) == problem)
        #expect(ModelProblemBannerModel.bannerProblem(for: AgentActivity()) == nil)
    }

    @Test func theActivityCarriesTheAgentsProblem() {
        var agent = StatusBarModelTests.agent()
        agent.modelProblem = AgentModelProblem(model: "m", source: .host)
        let session = Session(
            id: SessionID(host: HostID(rawValue: "h"), local: "s"), projectID: ProjectID(host: HostID(rawValue: "h"), local: "p"),
            name: "s", workspace: .root, status: .idle, agents: [agent], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
        #expect(AgentActivity(agent: agent.id, in: session).modelProblem == agent.modelProblem)
    }

    @Test func theChipCarriesTheProblemNoteOnlyWhileThereIsOne() {
        var agent = StatusBarModelTests.agent()
        func note() -> String? {
            StatusBarModel(
                StatusBarModel.Input(agent: agent, projectDefaults: nil, catalog: StatusBarModelTests.catalog, usage: nil, accountName: "P", limitActive: false),
                now: StatusBarModelTests.now
            ).modelProblemNote
        }
        #expect(note() == nil)
        agent.modelProblem = AgentModelProblem(model: "claude-old", source: .projectUser)
        #expect(note() == "Claude can't use the model claude-old")
    }

    @Test func settingsMarksADefaultTheProviderRefused() {
        var host = HostSettings(autoName: .init(enabled: true, model: ["m"]), xcslotShims: true)
        host.unavailableModels = [.claude: ["claude-old"]]
        #expect(AgentDefaultsPresentation.refusedNote("claude-old", provider: .claude, hostSettings: host, providerName: "Claude")
            == "Claude refused this model: agents using it can't run a turn")
        #expect(AgentDefaultsPresentation.refusedNote("claude-old", provider: .codex, hostSettings: host, providerName: "Codex") == nil)
        #expect(AgentDefaultsPresentation.refusedNote("opus", provider: .claude, hostSettings: host, providerName: "Claude") == nil)
        #expect(AgentDefaultsPresentation.refusedNote(nil, provider: .claude, hostSettings: host, providerName: "Claude") == nil)
        #expect(AgentDefaultsPresentation.refusedNote("claude-old", provider: .claude, hostSettings: nil, providerName: "Claude") == nil)
    }
}
