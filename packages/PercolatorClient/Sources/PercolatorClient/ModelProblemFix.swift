import Foundation
import PercolatorProtocol

/// What fixing an agent's refused model (`Agent.modelProblem`, #814) writes: always the one layer the model came from
/// (the project's Shared file excepted: a User override, so a committed file never changes from here).
public enum ModelProblemFix: Equatable, Sendable {
    /// The person's choice: another model, or the layer back to Default.
    public enum Action: Equatable, Sendable {
        case pick(String)
        case useDefault
    }

    /// `agent.setSettings` with these settings (the agent's other picks kept).
    case agent(AgentID, AgentSettings)
    /// `project.updateSetting` (User side only).
    case project(ProjectID, SettingWrite)
    /// `host.setSetting`.
    case host(key: String, value: HostSettingValue)

    /// Whether `source` has a Default to go back to: not the CLI's own default (nothing is set), not a Shared value (only a
    /// Shared write could fall through it), not an unknown source.
    public static func offersUseDefault(_ source: AgentModelProblem.Source) -> Bool {
        switch source {
        case .agent, .projectUser, .globalAgent, .host: true
        case .projectShared, .cliDefault, .unknown: false
        }
    }

    /// The writes `action` takes for `problem` on `agent` of `project` (`projectProvider` = its default provider), in order;
    /// nil when the source offers no such action. `agent.model` layers apply to every provider: a pick (one provider's
    /// model) goes there only for the provider the layer serves (the project's default; the host's goes to
    /// `<provider>.model`), else to the agent's own settings.
    public static func write(
        _ action: Action, for problem: AgentModelProblem, agent: Agent, project: ProjectID, projectProvider: ProviderID?
    ) -> [ModelProblemFix]? {
        if action == .useDefault, !offersUseDefault(problem.source) { return nil }
        let model: String? = if case .pick(let picked) = action { picked } else { nil }
        let provider = agent.resolvedProvider
        let ownPick: ModelProblemFix = {
            var settings = agent.settings ?? AgentSettings()
            settings.model = model
            return .agent(agent.id, settings)
        }()
        let hostDefault = ModelProblemFix.host(key: HostSettingKey.agentDefault(provider, .model), value: model.map { .string($0) } ?? .unset)
        switch problem.source {
        case .agent, .unknown:
            return [ownPick]
        case .projectUser, .projectShared:
            if model != nil, projectProvider.map({ $0 != provider }) ?? false { return [ownPick] }
            return [.project(project, SettingWrite(key: .model, user: model.map { .set(.string($0)) } ?? .remove))]
        case .globalAgent:
            let removal = ModelProblemFix.host(key: HostSettingKey.agentModel, value: .unset)
            return model == nil ? [removal] : [removal, hostDefault]
        case .host, .cliDefault:
            return [hostDefault]
        }
    }
}

extension DaemonStore {
    /// Sends `fixes` in order (`ModelProblemFix.write`), stopping at the first refused. The daemon clears
    /// `Agent.modelProblem` once the agent resolves to another model.
    public func apply(_ fixes: [ModelProblemFix]) async throws {
        for fix in fixes {
            switch fix {
            case let .agent(id, settings): try await setAgentSettings(id, settings)
            case let .project(id, write): try await updateProjectSetting(id, write)
            case let .host(key, value): try await setHostSetting(key, value)
            }
        }
    }
}
