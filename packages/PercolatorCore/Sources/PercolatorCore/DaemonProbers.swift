import PercolatorProtocol

/// The daemon's catalog probers: the accounts provider's and Codex's (a sibling: its default and stored Codex accounts;
/// catalog, plan and usage under `default:codex` or the account's id; only while codex is available). A sign-in is probed
/// by its account's provider's prober; a provider without one isn't probed. `projects` fills never-launched projects'
/// slash commands (#823).
struct DaemonProbers: Sendable {
    /// Claude's usage endpoint answers 429 readily and is undocumented: asked far less often than Codex's local RPC.
    static let claudeUsageRefreshInterval: Duration = .seconds(1800)

    let accounts: CatalogProber
    let codex: CatalogProber?
    let projects: ProjectCommandsProber?
    private let byProvider: [ProviderID: CatalogProber]

    init(
        accounts: CatalogProber, accountsProvider: ProviderID, providers: AgentProviders, usageRefreshInterval: Duration = .seconds(600),
        projects: ProjectCommandsProber? = nil
    ) {
        self.accounts = accounts
        self.projects = projects
        codex = providers[.codex].map { accounts.sibling(probing: $0, scope: .everyAccountWhileAvailable, usageRefreshInterval: usageRefreshInterval) }
        var byProvider = [accountsProvider: accounts]
        if let codex { byProvider[.codex] = codex }
        self.byProvider = byProvider
    }

    /// A System id probes as that provider's default account (its catalog and CLI defaults are recorded again).
    func afterSignIn(_ id: AccountID, provider: ProviderID) async {
        await byProvider[provider]?.probeAfterSignIn(Account.isSystem(id) ? Account.defaultID : id)
    }

    /// `usage.refresh` (#826): `key`'s provider's prober re-reads its usage in the background (a System key = that
    /// provider's default account); a provider without a prober does nothing.
    func refreshUsage(_ key: AccountID, provider: ProviderID) async {
        await byProvider[provider]?.requestUsageRefresh(Account.isSystem(key) ? Account.defaultID : key)
    }

    /// Probes each provider's default account again (#668: a CLI settings file changed).
    func reprobeDefaults() async {
        await accounts.reprobeDefault()
        await codex?.reprobeDefault()
    }

    func startAtLaunch() async {
        await accounts.startAtLaunch()
        await codex?.startAtLaunch()
        await projects?.start()
    }

    func shutdown() async {
        async let accountsDone: Void = accounts.shutdown()
        async let codexDone: Void? = codex?.shutdown()
        async let projectsDone: Void? = projects?.shutdown()
        _ = await (accountsDone, codexDone, projectsDone)
    }
}

extension ProjectCommandsProber {
    /// The daemon's: the accounts provider's (Claude's; Codex lists no slash commands), each project's config, under the
    /// account a new session there gets (one that can't be used, gone or another provider's, skips the probe).
    static func daemon(
        enabled: Bool, timeout: Duration, registry: ProcessGroupRegistry, accounts: AccountStore, loader: ConfigLoader,
        base: @escaping @Sendable () async -> [String: String], store: StateStore, hub: EventHub, manager: SessionManager
    ) -> ProjectCommandsProber {
        let provider = AgentProviders.accountsProvider
        let configs = ProjectConfigs(loader: loader, worktrees: WorktreeService())
        return ProjectCommandsProber(
            enabled: enabled, provider: provider, timeout: timeout, registry: registry, store: store, hub: hub,
            config: { await configs.config(for: $0) }, environment: base,
            overlay: { project in
                let account: AccountID?
                do { account = try await manager.accountForNewSession(request: nil, project: project, provider: provider.id) } catch { return nil }
                return try? await provider.accountOverlay(for: account, store: accounts)
            }
        )
    }
}
