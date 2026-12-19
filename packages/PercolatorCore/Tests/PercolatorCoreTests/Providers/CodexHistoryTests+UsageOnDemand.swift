import Foundation
import PercolatorProtocol
@testable import PercolatorCore
import Synchronization
import Testing

/// `CatalogProber`'s on-demand usage refresh (#826, `usage.refresh` when a usage popover opens): skipped while the entry
/// is under 5 min old or a probe for it runs, and for 1 h after one that read no usage.
extension CodexHistoryTests {
    /// A settable `now` for the prober.
    final class Now: Sendable {
        private let date = Mutex(ManagerFixture.now)
        var value: Date { date.withLock { $0 } }
        func advance(by seconds: TimeInterval) { date.withLock { $0 = $0.addingTimeInterval(seconds) } }
        var closure: @Sendable () -> Date { { self.value } }
    }

    @Test(.timeLimit(.minutes(1)))
    func anOnDemandRefreshProbesThenSkipsWhileTheEntryIsFresh() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let cache = RecordingHostCache()
        let now = Now()
        let prober = refreshProber(rig, accounts: try await accounts(rig), cache: cache, now: now.closure)
        try rig.fake.enqueue(try Self.accountProbe(plan: "plus", used: 20))
        #expect(await prober.refreshUsageOnDemand(Account.defaultID) == .probed)
        #expect(await cache.usage.map(\.account) == [Account.systemID(for: .codex)], "the default's usage under its System id")
        now.advance(by: CatalogProber.onDemandMinAge - 1)
        #expect(await prober.refreshUsageOnDemand(Account.defaultID) == .fresh)
        #expect(rig.fake.launchPIDs().count == 1)
        now.advance(by: 1)
        try rig.fake.enqueue(try Self.accountProbe(plan: "plus", used: 25))
        #expect(await prober.refreshUsageOnDemand(Account.defaultID) == .probed, "5 min old: probed again")
        #expect(await cache.usage.count == 2)
        #expect(await cache.catalogRecords.isEmpty, "usage only")
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aStoredAccountsFreshnessIsItsOwn() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let accounts = try await accounts(rig)
        let work = try await accounts.create(label: "Codex work", provider: .codex)
        let cache = RecordingHostCache()
        await cache.recordUsage(UsageWindow(utilization: 0.1), nil, modelWeekly: nil, account: Account.systemID(for: .codex), at: ManagerFixture.now)
        let prober = refreshProber(rig, accounts: accounts, cache: cache)
        try rig.fake.enqueue(try Self.accountProbe(plan: "pro", used: 40))
        #expect(await prober.refreshUsageOnDemand(work.id) == .probed, "the System entry's freshness doesn't hold it back")
        #expect(await cache.usage.last?.account == work.id)
        #expect(await prober.refreshUsageOnDemand(Account.defaultID) == .fresh)
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aProbeWithoutUsageBacksOffForAnHour() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let cache = RecordingHostCache()
        let now = Now()
        let prober = refreshProber(rig, accounts: try await accounts(rig), cache: cache, now: now.closure)
        try rig.fake.enqueue(["#request initialize", "#exit 3"])
        #expect(await prober.refreshUsageOnDemand(Account.defaultID) == .failed)
        now.advance(by: CatalogProber.onDemandBackoff - 1)
        #expect(await prober.refreshUsageOnDemand(Account.defaultID) == .backingOff)
        #expect(rig.fake.launchPIDs().count == 1, "no probe while backing off")
        now.advance(by: 1)
        try rig.fake.enqueue(try Self.accountProbe(plan: "plus", used: 30))
        #expect(await prober.refreshUsageOnDemand(Account.defaultID) == .probed)
        #expect(await cache.usage.count == 1)
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aSecondRequestWhileOneRunsIsSkippedAndShutdownEndsIt() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let cache = RecordingHostCache()
        let prober = refreshProber(rig, accounts: try await accounts(rig), cache: cache)
        try rig.fake.enqueue(["#sleep 30"] + (try Self.accountProbe(plan: "plus", used: 10)))
        await prober.requestUsageRefresh(Account.defaultID)
        #expect(await waitFor { rig.fake.launchPIDs().count == 1 })
        #expect(await prober.refreshUsageOnDemand(Account.defaultID) == .inFlight, "the launched probe holds the account")
        await prober.shutdown() // kills the probe in flight
        #expect(rig.fake.launchPIDs().count == 1)
        #expect(await cache.usage.isEmpty)
        #expect(await prober.refreshUsageOnDemand(Account.defaultID) == .off, "nothing after shutdown")
        await prober.requestUsageRefresh(Account.defaultID)
        #expect(rig.fake.launchPIDs().count == 1)
        // The killed probe leaves the registry once its reap lands, a moment after `shutdown` returns.
        #expect(await waitFor { rig.registry.live.isEmpty && rig.fake.launchHasExited(0) })
    }

    @Test(.timeLimit(.minutes(1)))
    func theDaemonsProbersSendASystemKeyToItsProvidersDefaultAccount() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let cache = RecordingHostCache()
        let fake = rig.fake
        let base = ["PATH": "/usr/bin:/bin", "HOME": rig.temp.url.path]
        let accountsProber = CatalogProber(
            enabled: true, timeout: TestTiming.beyondTheTimeLimit, registry: rig.registry, accounts: try await accounts(rig), hostCache: cache,
            config: {
                var config = CatalogProbeTests.emptyConfig
                config.codexBinaryPath = fake.executable.path
                config.env = fake.environment
                return config
            },
            environment: { base }, home: rig.temp.url, now: { ManagerFixture.now })
        let probers = DaemonProbers(accounts: accountsProber, accountsProvider: .claude, providers: AgentProviders([ClaudeProvider(), rig.provider]))
        try rig.fake.enqueue(try Self.accountProbe(plan: "plus", used: 20))
        await probers.refreshUsage(Account.systemID(for: .codex), provider: .codex)
        #expect(await waitFor { await cache.usage.map(\.account) == [Account.systemID(for: .codex)] })
        await probers.refreshUsage("x", provider: ProviderID(rawValue: "gemini")) // no prober: nothing
        await probers.shutdown()
        #expect(rig.fake.launchPIDs().count == 1)
        rig.expectEveryLaunchGone()
    }

    /// Signing System in (ADR 0054: its home starts signed out) probes it as the provider's default account, so the
    /// catalog recorded while it was signed out is replaced.
    @Test(.timeLimit(.minutes(1)))
    func aSystemSignInReprobesTheDefaultAccountsCatalog() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let cache = RecordingHostCache()
        await cache.setStoredCatalog(true, provider: .codex)
        let fake = rig.fake
        let accountsProber = CatalogProber(
            enabled: true, timeout: TestTiming.beyondTheTimeLimit, registry: rig.registry, accounts: try await accounts(rig), hostCache: cache,
            config: {
                var config = CatalogProbeTests.emptyConfig
                config.codexBinaryPath = fake.executable.path
                config.env = fake.environment
                return config
            },
            environment: { ["PATH": "/usr/bin:/bin", "HOME": rig.temp.url.path] }, home: rig.temp.url, now: { ManagerFixture.now })
        let probers = DaemonProbers(accounts: accountsProber, accountsProvider: .claude, providers: AgentProviders([ClaudeProvider(), rig.provider]))
        try rig.fake.enqueue(try Self.accountProbe(plan: "plus", used: 20))
        await probers.afterSignIn(Account.systemID(for: .codex), provider: .codex)
        #expect(await waitFor { await cache.catalogRecords.map(\.provider) == [.codex] })
        await probers.shutdown()
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aProbeFromAnotherPathHoldsTheAccountToo() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let cache = RecordingHostCache()
        let prober = refreshProber(rig, accounts: try await accounts(rig), cache: cache)
        try rig.fake.enqueue(["#sleep 30"] + (try Self.accountProbe(plan: "plus", used: 10)))
        await prober.reprobeDefault() // a settings-file reprobe, not an on-demand one
        #expect(await waitFor { rig.fake.launchPIDs().count == 1 })
        #expect(await prober.refreshUsageOnDemand(Account.defaultID) == .inFlight, "never a second get_usage at once")
        await prober.shutdown() // kills the reprobe in flight
        #expect(rig.fake.launchPIDs().count == 1)
        #expect(await waitFor { rig.registry.live.isEmpty && rig.fake.launchHasExited(0) })
    }

    @Test(.timeLimit(.minutes(1)))
    func anAccountNeedingSignInOrAnUnavailableCLIIsNotProbed() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let accounts = try await accounts(rig)
        let stale = try await accounts.create(label: "Codex old", provider: .codex)
        _ = try await accounts.update(stale.id) { $0.needsReauth = true }
        let cache = RecordingHostCache()
        #expect(await refreshProber(rig, accounts: accounts, cache: cache).refreshUsageOnDemand(stale.id) == .unavailable)
        let missing = refreshProber(rig, accounts: accounts, cache: cache, binaryPath: rig.temp.url.appending(path: "no-codex").path)
        #expect(await missing.refreshUsageOnDemand(Account.defaultID) == .unavailable)
        #expect(rig.fake.launchPIDs().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func usageTheCacheDidNotKeepCountsAsAFailure() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let prober = refreshProber(rig, accounts: try await accounts(rig), cache: NoHostCache())
        try rig.fake.enqueue(try Self.accountProbe(plan: "plus", used: 20))
        #expect(await prober.refreshUsageOnDemand(Account.defaultID) == .failed, "nothing fresh recorded: every open would probe again")
        #expect(await prober.refreshUsageOnDemand(Account.defaultID) == .backingOff)
        #expect(rig.fake.launchPIDs().count == 1)
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func anyProbeThatReadsUsageEndsTheBackoff() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let cache = RecordingHostCache()
        let now = Now()
        let prober = refreshProber(rig, accounts: try await accounts(rig), cache: cache, now: now.closure)
        try rig.fake.enqueue(["#request initialize", "#exit 3"])
        #expect(await prober.refreshUsageOnDemand(Account.defaultID) == .failed)
        try rig.fake.enqueue(try Self.accountProbe(plan: "plus", used: 20))
        #expect(await prober.probe(Account.defaultID, usageOnly: true), "the loop's pass reads usage")
        now.advance(by: CatalogProber.onDemandMinAge)
        try rig.fake.enqueue(try Self.accountProbe(plan: "plus", used: 25))
        #expect(await prober.refreshUsageOnDemand(Account.defaultID) == .probed, "no longer backing off")
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aDisabledProberNeverProbesOnDemand() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let cache = RecordingHostCache()
        let prober = refreshProber(rig, accounts: try await accounts(rig), cache: cache, enabled: false)
        #expect(await prober.refreshUsageOnDemand(Account.defaultID) == .off)
        await prober.requestUsageRefresh(Account.defaultID)
        await prober.shutdown()
        #expect(rig.fake.launchPIDs().isEmpty)
    }
}
