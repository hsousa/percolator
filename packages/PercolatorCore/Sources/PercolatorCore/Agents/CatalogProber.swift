import Foundation
import os
import PercolatorProtocol

/// Probes one provider's accounts in the background and records what they report in the host cache: at startup the
/// default account, then each stored account of that provider that isn't `needsReauth` (at most `maxStoredAccounts`, one
/// at a time), and an account once after it signs in. Another provider's account is never probed. Off
/// (`enabled: false`) it never starts a process. `shutdown` cancels every probe, killing one in flight, and nothing
/// starts after it. Plan and usage go under the probed account's id, the default account's under its provider's System
/// id (`Account.systemID(for:)`: Claude's `default`, Codex's `default:codex`).
actor CatalogProber {
    /// What a prober probes and records.
    enum Scope: Sendable {
        /// The accounts provider's: the catalog, the slash commands, each account's plan (and usage, when the probe
        /// reads any).
        case everyAccount
        /// Another provider's (Codex's): only while the provider is available at startup; the catalog and each account's
        /// plan and usage, no slash commands.
        case everyAccountWhileAvailable
    }

    static let maxStoredAccounts = 16
    /// How long a probe waits for the CLI's answer by default.
    static let defaultTimeout: Duration = .seconds(10)
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "catalog-probe")

    private let enabled: Bool
    /// Whose CLI is probed: the accounts' provider unless a second prober names another.
    private let provider: any AgentProvider
    private let scope: Scope
    private let timeout: Duration
    private let registry: ProcessGroupRegistry
    private let accounts: AccountStore
    private let hostCache: any HostCaching
    /// The global config (`claude.binaryPath`, `env`, `agent.env`), read at each probe.
    private let config: @Sendable () -> ResolvedConfig
    private let environment: @Sendable () async -> [String: String]
    private let home: URL
    private let now: @Sendable () -> Date
    /// Between usage-only re-probes after the startup pass; nil = none (Claude has no no-turn usage source, #295).
    private let usageRefreshInterval: Duration?
    /// Paces the refresh loop (tests inject a `ManualClock`).
    private let clock: any Clock<Duration>
    /// Gets the default account's CLI defaults after each probe that read them (#668: the host's "CLI default").
    private let cliDefaults: (@Sendable (ProviderID, AgentSettings) async -> Void)?
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var stopped = false

    /// What an on-demand usage refresh did (`refreshUsageOnDemand`, #826).
    enum OnDemandRefresh: Equatable, Sendable {
        /// Probed and read usage.
        case probed
        /// Probed without leaving a fresh entry (no answer, timeout, null or 429, or the cache kept nothing): on-demand
        /// refreshes back off.
        case failed
        /// The entry is younger than `onDemandMinAge`.
        case fresh
        /// A probe for the account runs already, from any path (startup, loop, sign-in, reprobe, on demand).
        case inFlight
        /// Within `onDemandBackoff` of a failed one.
        case backingOff
        /// The CLI isn't available or the account needs a new sign-in: the loop skips it too.
        case unavailable
        /// Switched off or shut down.
        case off
    }

    /// An entry this young is left alone.
    static let onDemandMinAge: TimeInterval = 5 * 60
    /// After a failed on-demand probe; Claude caches its usage endpoint's 429 about this long.
    static let onDemandBackoff: TimeInterval = 60 * 60
    /// Probes running from any path, counted by usage key.
    private var probing: [AccountID: Int] = [:]
    /// Until when on-demand refreshes skip a usage key after a failed one; any probe that reads usage clears it.
    private var onDemandBackoffUntil: [AccountID: Date] = [:]

    init(
        enabled: Bool, provider: any AgentProvider = AgentProviders.accountsProvider, scope: Scope = .everyAccount, timeout: Duration,
        registry: ProcessGroupRegistry,
        accounts: AccountStore, hostCache: any HostCaching,
        config: @escaping @Sendable () -> ResolvedConfig, environment: @escaping @Sendable () async -> [String: String],
        home: URL, now: @escaping @Sendable () -> Date = { Date() }, usageRefreshInterval: Duration? = nil,
        clock: any Clock<Duration> = ContinuousClock(), cliDefaults: (@Sendable (ProviderID, AgentSettings) async -> Void)? = nil
    ) {
        self.cliDefaults = cliDefaults
        self.enabled = enabled
        self.provider = provider
        self.scope = scope
        self.timeout = timeout
        self.registry = registry
        self.accounts = accounts
        self.hostCache = hostCache
        self.config = config
        self.environment = environment
        self.home = home
        self.now = now
        self.usageRefreshInterval = usageRefreshInterval
        self.clock = clock
    }

    /// A prober with this one's settings (switch, timeout, registry, accounts, cache, config, environment, home) for
    /// another provider and scope.
    nonisolated func sibling(probing provider: any AgentProvider, scope: Scope, usageRefreshInterval: Duration? = nil) -> CatalogProber {
        CatalogProber(
            enabled: enabled, provider: provider, scope: scope, timeout: timeout, registry: registry, accounts: accounts, hostCache: hostCache,
            config: config, environment: environment, home: home, now: now, usageRefreshInterval: usageRefreshInterval, clock: clock,
            cliDefaults: cliDefaults
        )
    }

    /// Probes the default account again in the background (#668: its CLI settings file changed); nothing once stopped
    /// or switched off.
    func reprobeDefault() {
        spawn { _ = await $0.probe(Account.defaultID) }
    }

    /// Starts the startup probe in the background (skipped when the provider's CLI can't be found), then, with a
    /// `usageRefreshInterval`, the repeating usage-only refresh (`refreshUsageNow` each interval) until `shutdown`.
    func startAtLaunch() {
        spawn {
            await $0.probeAll()
            await $0.refreshUsageRepeatedly()
        }
    }

    /// Re-probes usage every `usageRefreshInterval` until cancelled. A failing pass never ends the loop.
    private func refreshUsageRepeatedly() async {
        guard let interval = usageRefreshInterval else { return }
        while !Task.isCancelled {
            do { try await clock.sleep(for: interval) } catch { return }
            if Task.isCancelled { return }
            await refreshUsageNow()
        }
    }

    /// One usage-only pass (the loop's body): the default account, then the stored ones that don't need a new sign-in
    /// (same cap and order as `probeAll`), each recording only plan and usage (the catalog and commands stay). No
    /// account is skipped for a running agent: its live `account/rateLimits/updated` events and this read agree.
    func refreshUsageNow() async {
        guard await isAvailable() else { return }
        _ = await probe(Account.defaultID, usageOnly: true)
        for account in await storedTargets() {
            if Task.isCancelled { break }
            _ = await probe(account.id, usageOnly: true)
        }
    }

    private func storedTargets() async -> [Account] {
        Array(await accounts.list().filter { owns($0) && !$0.needsReauth }.prefix(Self.maxStoredAccounts))
    }

    /// Whether the CLI resolves (and, `.everyAccountWhileAvailable`, reports itself available).
    private func isAvailable() async -> Bool {
        let config = config()
        let defaultEnvironment = provider.launchEnvironment(base: await environment(), config: config, accountOverlay: [:])
        guard provider.resolveBinary(config: config, environment: defaultEnvironment) != nil else { return false }
        if scope == .everyAccountWhileAvailable {
            return await provider.info(config: config, environment: defaultEnvironment).available
        }
        return true
    }

    /// `refreshUsageOnDemand` in the background (`usage.refresh`); nothing once stopped or switched off.
    func requestUsageRefresh(_ account: AccountID) {
        spawn { _ = await $0.refreshUsageOnDemand(account) }
    }

    /// Re-reads `account`'s usage now (the default, or a stored account of this provider) unless its entry is younger
    /// than `onDemandMinAge`, a probe for it runs (any path), one left no fresh entry within `onDemandBackoff`, or the
    /// loop would skip it (CLI unavailable, account `needsReauth`). Usage only, like the refresh loop, which it never
    /// delays or blocks.
    func refreshUsageOnDemand(_ account: AccountID) async -> OnDemandRefresh {
        guard enabled, !stopped else { return .off }
        let key = usageKey(account)
        if let until = onDemandBackoffUntil[key], now() < until { return .backingOff }
        if probing[key] != nil { return .inFlight }
        if isFresh(await hostCache.usageUpdatedAt(account: key)) { return .fresh }
        if account != Account.defaultID, await accounts.account(account)?.needsReauth == true { return .unavailable }
        guard await isAvailable() else { return .unavailable }
        // Checked again after the suspensions above (`probeReading` claims the key before its first one).
        guard probing[key] == nil else { return .inFlight }
        let read = await probeReading(account, usageOnly: true)?.usage != nil
        guard read, isFresh(await hostCache.usageUpdatedAt(account: key)) else {
            onDemandBackoffUntil[key] = now().addingTimeInterval(Self.onDemandBackoff)
            return .failed
        }
        return .probed
    }

    private func isFresh(_ updated: Date?) -> Bool {
        updated.map { now().timeIntervalSince($0) < Self.onDemandMinAge } ?? false
    }

    /// Where `account`'s plan and usage are kept: the default's under `systemAccount`.
    private func usageKey(_ account: AccountID) -> AccountID {
        account == Account.defaultID ? systemAccount : account
    }

    /// Probes `account` once in the background (a sign-in just succeeded).
    func probeAfterSignIn(_ account: AccountID) {
        spawn { _ = await $0.probe(account) }
    }

    /// Cancels every probe (a probe in flight is killed) and waits for them; nothing starts afterwards.
    func shutdown() async {
        stopped = true
        let running = tasks.values
        tasks = [:]
        for task in running { task.cancel() }
        for task in running { await task.value }
    }

    /// Whether a stored account is this prober's to probe: its provider's; the accounts provider's prober
    /// (`.everyAccount`, whose provider may be injected) also owns Claude's, the registry's default provider.
    private func owns(_ account: Account) -> Bool {
        let owner = ProviderID(rawValue: account.provider)
        return owner == provider.id || (scope == .everyAccount && owner == .claude)
    }

    /// Where the default account's plan and usage go: the accounts provider's System id (`default`) for
    /// `.everyAccount`, else the probed provider's (`Account.systemID(for:)`, Codex's `default:codex`).
    private var systemAccount: AccountID {
        scope == .everyAccount ? Account.defaultID : Account.systemID(for: provider.id)
    }

    /// Runs on the actor, so the task is in `tasks` before it can finish.
    private func spawn(_ work: @escaping @Sendable (CatalogProber) async -> Void) {
        guard enabled, !stopped else { return }
        let id = UUID()
        tasks[id] = Task {
            await work(self)
            self.finished(id)
        }
    }

    private func finished(_ id: UUID) {
        tasks[id] = nil
    }

    /// The default account, then the stored ones that don't need a new sign-in, one at a time.
    func probeAll() async {
        let config = config()
        let defaultEnvironment = provider.launchEnvironment(base: await environment(), config: config, accountOverlay: [:])
        guard provider.resolveBinary(config: config, environment: defaultEnvironment) != nil else {
            Self.logger.info("\(self.provider.id, privacy: .public) not found; no startup probe")
            return
        }
        if scope == .everyAccountWhileAvailable {
            let info = await provider.info(config: config, environment: defaultEnvironment)
            guard info.available else {
                Self.logger.info("\(self.provider.id, privacy: .public) unavailable; no startup probe")
                return
            }
        }
        var probed = 1
        var answered = await probe(Account.defaultID) ? 1 : 0
        for account in await storedTargets() {
            if Task.isCancelled { break }
            probed += 1
            if await probe(account.id) { answered += 1 }
        }
        Self.logger.info("\(self.provider.id, privacy: .public) startup probe: \(probed) account(s) probed, \(answered) answered")
    }

    /// Probes one account (the default, or a stored account of the probed provider: any other is false, nothing started)
    /// and records its plan (nil clears a stored one; an unread plan changes nothing) and usage under the account (the
    /// default's under the provider's System id), and the catalog and (`.everyAccount`) the slash commands under the
    /// probed provider: the default account's always, a stored account's only while the cache has none for that provider
    /// (the host-wide ones are the default account's). Returns false when the CLI gave no answer.
    @discardableResult
    func probe(_ account: AccountID, usageOnly: Bool = false) async -> Bool {
        await probeReading(account, usageOnly: usageOnly) != nil
    }

    /// `probe`, answering what the CLI reported (nil: no answer, nothing recorded).
    private func probeReading(_ account: AccountID, usageOnly: Bool) async -> CatalogProbeResult? {
        // Claimed before the first suspension, so an on-demand refresh that checked `probing` can't start beside it.
        let key = usageKey(account)
        probing[key, default: 0] += 1
        defer {
            probing[key, default: 1] -= 1
            if probing[key] == 0 { probing[key] = nil }
        }
        // An id the store doesn't have is the overlay's to refuse.
        if account != Account.defaultID, let stored = await accounts.account(account), !owns(stored) { return nil }
        guard !Task.isCancelled, let overlay = try? await provider.accountOverlay(for: account, store: accounts) else { return nil }
        let config = config()
        let base = await environment()
        let agentEnvironment = provider.launchEnvironment(base: base, config: config, accountOverlay: overlay)
        guard let binary = provider.resolveBinary(config: config, environment: agentEnvironment) else { return nil }
        let configuration = provider.probeConfiguration(binary: binary, config: config, baseEnvironment: base, accountOverlay: overlay, home: home)
        guard let result = await provider.probe(configuration, timeout: timeout, registry: registry) else { return nil }
        // Under the provider probed: another provider's catalog and commands are never touched.
        if !usageOnly {
            let providerID = provider.id
            let hasCatalog = await hostCache.hasCatalog(provider: providerID)
            let hasCommands = await hostCache.hasSlashCommands(provider: providerID)
            if account == Account.defaultID || !hasCatalog {
                await hostCache.recordCatalog(result.models, provider: providerID)
            }
            if scope == .everyAccount, account == Account.defaultID || !hasCommands {
                await hostCache.recordSlashCommands(result.commands, provider: providerID)
                await hostCache.recordSlashCommandDetails(result.commandDetails, provider: providerID)
            }
        }
        if result.planRead { await hostCache.recordPlan(result.plan, account: key, at: now()) }
        if let usage = result.usage {
            await hostCache.recordUsage(usage.fiveHour, usage.sevenDay, modelWeekly: usage.modelWeekly, account: key, at: now())
            onDemandBackoffUntil[key] = nil
        }
        if account == Account.defaultID, let applied = result.cliDefaults { await cliDefaults?(provider.id, applied) }
        return result
    }
}

/// Whether the daemon executable runs the startup catalog probe. On in Release; a DEBUG daemon turns it off with
/// `PERCOLATOR_CATALOG_PROBE=0` (UI-test daemons do, so they never start an extra `claude`).
public enum CatalogProbeSwitch {
    public static func isEnabled(environment: [String: String] = ProcessInfo.processInfo.environment, debug: Bool = PercolatorHome.isDebugBuild) -> Bool {
        guard debug else { return true }
        return environment["PERCOLATOR_CATALOG_PROBE"] != "0"
    }
}
