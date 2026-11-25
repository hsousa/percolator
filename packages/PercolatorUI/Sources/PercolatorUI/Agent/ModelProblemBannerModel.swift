import Foundation
import PercolatorClient
import PercolatorProtocol

/// What the refused-model banner (#814) says: which model, where it came from, and what each action changes. Pure, so the
/// wording is tested.
public struct ModelProblemBannerModel: Equatable, Sendable {
    public let title: String
    /// Where the model came from and where Pick model… writes.
    public let detail: String
    /// The Use Default button's title; nil hides it (`ModelProblemFix.offersUseDefault`).
    public let useDefaultTitle: String?

    public init(problem: AgentModelProblem, providerName: String) {
        title = if let model = problem.model {
            String(localized: "\(providerName) can't use the model \(model)", bundle: #bundle)
        } else {
            String(localized: "\(providerName) can't use its default model", bundle: #bundle)
        }
        detail = Self.detail(problem.source)
        useDefaultTitle = ModelProblemFix.offersUseDefault(problem.source) ? Self.useDefault(problem.source) : nil
    }

    /// The banner for `activity`: none while a turn runs (it may be the one that works) or during a usage limit (that
    /// banner says what to do first).
    public static func bannerProblem(for activity: AgentActivity) -> AgentModelProblem? {
        activity.isTurnActive || activity.limit != nil ? nil : activity.modelProblem
    }

    private static func detail(_ source: AgentModelProblem.Source) -> String {
        switch source {
        case .agent: String(localized: "This agent's own pick. Pick another model for it.", bundle: #bundle)
        case .projectUser: String(localized: "From this project's default (User · .percolator.local.json). Pick model… changes that default.", bundle: #bundle)
        case .projectShared:
            String(localized: "From this project's shared default (.percolator.json). Pick model… sets your own default in .percolator.local.json; the shared file stays as it is.", bundle: #bundle)
        case .globalAgent:
            String(localized: "From agent.model in this Mac's config, which every provider reads. Pick model… removes it and sets this Mac's default in Settings > Agents.", bundle: #bundle)
        case .host: String(localized: "From this Mac's default in Settings > Agents. Pick model… changes it.", bundle: #bundle)
        case .cliDefault: String(localized: "The CLI's own default: nothing picks a model. Pick model… sets this Mac's default in Settings > Agents.", bundle: #bundle)
        case .unknown: String(localized: "Pick another model for this agent.", bundle: #bundle)
        }
    }

    private static func useDefault(_ source: AgentModelProblem.Source) -> String {
        switch source {
        case .agent: String(localized: "Use the default", bundle: #bundle)
        case .projectUser: String(localized: "Reset the project default", bundle: #bundle)
        case .globalAgent: String(localized: "Remove agent.model", bundle: #bundle)
        default: String(localized: "Reset this Mac's default", bundle: #bundle)
        }
    }
}
