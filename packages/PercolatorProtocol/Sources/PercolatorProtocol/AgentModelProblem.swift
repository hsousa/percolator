import Foundation

/// The provider refused the model an agent's turn ran with (Claude `model_not_found`, Codex `modelNotFound`), and which
/// layer that model came from, so a client can offer to pick another or reset that layer. On `Agent.modelProblem`; live
/// only: the daemon clears it on a successful turn, when the agent's effective model changes, and at restart. Added in
/// 135 (#814).
public struct AgentModelProblem: Codable, Hashable, Sendable {
    /// Where the refused model was set (`AgentSettings.resolved` order).
    public enum Source: String, Codable, Hashable, Sendable {
        /// The agent's own pick (`agent.setSettings`).
        case agent
        /// The project's User layer (`.percolator.local.json`, or the non-git project's own settings).
        case projectUser
        /// The project's Shared layer (`.percolator.json`, committed).
        case projectShared
        /// The global config's provider-neutral `agent.model` (legacy; outranks the host default).
        case globalAgent
        /// The provider's host default (`<provider>.model`).
        case host
        /// No layer set one: the CLI's own default.
        case cliDefault
        /// A source from a newer peer.
        case unknown

        public init(from decoder: any Decoder) throws {
            self = Source(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    /// The refused model id; nil when unknown (the CLI's own default it didn't name).
    public var model: String?
    public var source: Source

    public init(model: String?, source: Source) {
        self.model = model
        self.source = source
    }

    private enum CodingKeys: String, CodingKey { case model, source }

    /// Tolerant `model` (malformed or blank -> nil); a missing or non-string `source` fails it.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        source = try container.decode(Source.self, forKey: .source)
        model = (try? container.decodeIfPresent(String.self, forKey: .model)).flatMap { $0.isEmpty ? nil : $0 }
    }
}
