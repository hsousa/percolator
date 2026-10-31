import Foundation

/// The agent providers this daemon knows, by `ProviderID`.
struct AgentProviders: Sendable {
    private let byID: [ProviderID: any AgentProvider]
    /// The ids in registration order, each once.
    let ids: [ProviderID]

    /// Registers `providers` in order; of two with the same id, the first is kept.
    init(_ providers: [any AgentProvider]) {
        var byID: [ProviderID: any AgentProvider] = [:]
        var ids: [ProviderID] = []
        for provider in providers where byID[provider.id] == nil {
            byID[provider.id] = provider
            ids.append(provider.id)
        }
        self.byID = byID
        self.ids = ids
    }

    /// The provider registered under `id`, nil for an unknown one.
    subscript(id: ProviderID) -> (any AgentProvider)? { byID[id] }

    /// What the daemon ships with: Claude.
    static let `default` = AgentProviders([ClaudeProvider()])

    /// The provider the account registry (`AccountStore`) belongs to: Claude's. A session's account variables, the
    /// catalog probe, browser sign-in and identity reads go through it.
    static let accountsProvider: any AgentProvider = ClaudeProvider()
}
