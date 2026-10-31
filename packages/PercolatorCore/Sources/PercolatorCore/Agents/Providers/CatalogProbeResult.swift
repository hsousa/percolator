import PercolatorProtocol

/// What a provider's token-free probe offered (`AgentProvider.probe`): the model catalog, the account's plan and the
/// slash command names.
struct CatalogProbeResult: Equatable, Sendable {
    var models: [ClaudeModel]
    var plan: String?
    var commands: [String] = []
}
