import Foundation
import os
import PercolatorProtocol

/// Asks a model for a session's title and branch. The seam `SessionNamer` is tested through (no tokens).
protocol NameGenerating: Sendable {
    /// Nil on any failure; the caller keeps the placeholder. Cancelling the calling task ends the attempt (and its process).
    /// `provider` is the session's: the one-shot runs on it.
    func generate(task: String, instructions: String?, model: String, provider: ProviderID, account: AccountID?) async -> GeneratedName?
}

/// The provider-neutral naming one-shot (spec §2 "One-shot"): the checks every provider shares (a model that reads as a flag
/// or as the on-device token never launches; the account must be the provider's and signed in), then the binary and
/// environment an agent of `account` would get (from the global config), handed as a `NameRequest` to the provider's
/// `generateName`, which runs the process and is always done with it before this returns.
struct ProviderNameGenerator: NameGenerating {
    static let defaultTimeout: Duration = .seconds(30)
    /// A configured model that means "the session's provider's cheapest naming model" (`AgentProvider.namingModel`), any case.
    static let cheapestToken = "cheapest"
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "naming")

    let accounts: AccountStore
    let providers: AgentProviders
    /// The host's model catalog for a provider (may be empty).
    let catalog: @Sendable (ProviderID) async -> [ModelInfo]
    /// The global config (`<provider>.binaryPath`, `env`, `agent.env`), read at each launch.
    let config: @Sendable () -> ResolvedConfig
    let environment: @Sendable () async -> [String: String]
    let home: URL
    let timeout: Duration
    let registry: ProcessGroupRegistry

    init(
        accounts: AccountStore, providers: AgentProviders = .default, catalog: @escaping @Sendable (ProviderID) async -> [ModelInfo],
        config: @escaping @Sendable () -> ResolvedConfig, environment: @escaping @Sendable () async -> [String: String],
        home: URL, timeout: Duration = defaultTimeout, registry: ProcessGroupRegistry = .shared
    ) {
        self.accounts = accounts
        self.providers = providers
        self.catalog = catalog
        self.config = config
        self.environment = environment
        self.home = home
        self.timeout = timeout
        self.registry = registry
    }

    func generate(
        task: String, instructions: String?, model: String, provider providerID: ProviderID, account: AccountID?
    ) async -> GeneratedName? {
        guard let (provider, request) = await prepare(
            task: task, instructions: instructions, model: model, provider: providerID, account: account
        ) else { return nil }
        return await provider.generateName(request, timeout: timeout, registry: registry)
    }

    /// The checks and launch every one-shot shares (naming, the outcome judge #1014): the provider, the resolved model, the
    /// account's overlay and the binary; nil (logged) when any of them can't be had.
    func prepare(
        task: String, instructions: String?, model: String, provider providerID: ProviderID, account: AccountID?
    ) async -> (any AgentProvider, NameRequest)? {
        // The model may come from a repo's config: one that would read as a flag never reaches the command line, nor
        // does the on-device token (`OnDeviceNameGenerator` answers it).
        let requested = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !Task.isCancelled, !requested.isEmpty, !requested.hasPrefix("-"), !OnDeviceNameGenerator.handles(requested) else { return nil }
        guard let provider = providers[providerID] else {
            Self.logger.info("provider \(providerID, privacy: .public) isn't registered; no naming one-shot")
            return nil
        }
        let model: String
        if requested.lowercased() == Self.cheapestToken {
            guard let cheapest = provider.namingModel(catalog: await catalog(providerID)) else {
                Self.logger.info("\(providerID, privacy: .public) has no naming model; no naming one-shot")
                return nil
            }
            model = cheapest
        } else {
            model = requested
        }
        let id = account ?? Account.defaultID
        if id != Account.defaultID {
            guard let stored = await accounts.account(id) else { return nil }
            // Another provider's account (a Codex one's directory is its `CODEX_HOME`): the one-shot never runs under it
            // and its overlay is never asked for (which would prepare that directory).
            guard ProviderID(rawValue: stored.provider) == provider.id else {
                Self.logger.info("account \(id, privacy: .public) isn't \(provider.id, privacy: .public)'s; no naming one-shot")
                return nil
            }
            guard !stored.needsReauth else {
                Self.logger.info("account \(id, privacy: .public) needs a new sign-in; no naming one-shot")
                return nil
            }
        }
        guard let overlay = try? await provider.accountOverlay(for: id, store: accounts) else { return nil }
        let config = config()
        let agentEnvironment = provider.launchEnvironment(base: await environment(), config: config, accountOverlay: overlay)
        guard let binary = provider.resolveBinary(config: config, environment: agentEnvironment) else {
            Self.logger.info("\(provider.id, privacy: .public) not found; no naming one-shot")
            return nil
        }
        let request = NameRequest(
            binary: binary, environment: agentEnvironment, directory: home, task: task, instructions: instructions, model: model
        )
        return (provider, request)
    }
}

/// The outcome judge (#1014) on the session's provider's cheapest naming model (`ProviderNameGenerator.cheapestToken`),
/// under the session's account, launched like a naming one-shot.
struct ProviderTurnOutcomeJudge: TurnOutcomeJudging {
    let launcher: ProviderNameGenerator

    func isFinished(finalMessage: String, provider: ProviderID, account: AccountID?) async -> Bool? {
        guard let (agentProvider, request) = await launcher.prepare(
            task: finalMessage, instructions: nil, model: ProviderNameGenerator.cheapestToken, provider: provider, account: account
        ) else { return nil }
        return await agentProvider.judgeFinished(request, timeout: launcher.timeout, registry: launcher.registry)
    }
}
