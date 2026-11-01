import Foundation
import PercolatorProtocol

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

    /// What clients are told about `id`: its provider's `info`, or `ProviderInfo.unknown` when none is registered.
    func info(for id: ProviderID, config: ResolvedConfig, environment: [String: String]) async -> ProviderInfo {
        guard let provider = byID[id] else { return .unknown(id) }
        return await provider.info(config: config, environment: environment)
    }

    /// Every registered provider's `info`, in registration order.
    func infos(config: ResolvedConfig, environment: [String: String]) async -> [ProviderInfo] {
        var infos: [ProviderInfo] = []
        for id in ids {
            infos.append(await info(for: id, config: config, environment: environment))
        }
        return infos
    }

    /// `environment` without any registered provider's inherited account variables pointing under `accountsRoot`
    /// (`AgentProvider.clearingInheritedAccount`, each provider in turn).
    func clearingInheritedAccounts(_ environment: [String: String], accountsRoot: URL) -> [String: String] {
        ids.compactMap { byID[$0] }.reduce(environment) { $1.clearingInheritedAccount($0, accountsRoot: accountsRoot) }
    }

    /// What the daemon ships with: Claude and Codex.
    static let `default` = AgentProviders([ClaudeProvider(), CodexProvider()])

    /// The provider the account registry (`AccountStore`) belongs to: Claude's. A session's account variables, the
    /// catalog probe, browser sign-in and identity reads go through it.
    static let accountsProvider: any AgentProvider = ClaudeProvider()
}
