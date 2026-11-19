import PercolatorProtocol

/// The daemon's catalog probers: the accounts provider's and Codex's (a sibling: its default and stored Codex accounts;
/// catalog, plan and usage under `default:codex` or the account's id; only while codex is available). A sign-in is probed
/// by its account's provider's prober; a provider without one isn't probed.
struct DaemonProbers: Sendable {
    /// Claude's usage endpoint answers 429 readily and is undocumented: asked far less often than Codex's local RPC.
    static let claudeUsageRefreshInterval: Duration = .seconds(1800)

    let accounts: CatalogProber
    let codex: CatalogProber?
    private let byProvider: [ProviderID: CatalogProber]

    init(accounts: CatalogProber, accountsProvider: ProviderID, providers: AgentProviders, usageRefreshInterval: Duration = .seconds(600)) {
        self.accounts = accounts
        codex = providers[.codex].map { accounts.sibling(probing: $0, scope: .everyAccountWhileAvailable, usageRefreshInterval: usageRefreshInterval) }
        var byProvider = [accountsProvider: accounts]
        if let codex { byProvider[.codex] = codex }
        self.byProvider = byProvider
    }

    func afterSignIn(_ id: AccountID, provider: ProviderID) async {
        await byProvider[provider]?.probeAfterSignIn(id)
    }

    /// Probes each provider's default account again (#668: a CLI settings file changed).
    func reprobeDefaults() async {
        await accounts.reprobeDefault()
        await codex?.reprobeDefault()
    }

    func startAtLaunch() async {
        await accounts.startAtLaunch()
        await codex?.startAtLaunch()
    }

    func shutdown() async {
        async let accountsDone: Void = accounts.shutdown()
        async let codexDone: Void? = codex?.shutdown()
        _ = await (accountsDone, codexDone)
    }
}
