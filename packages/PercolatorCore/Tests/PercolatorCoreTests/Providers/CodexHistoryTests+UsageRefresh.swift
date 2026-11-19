import Foundation
import PercolatorProtocol
@testable import PercolatorCore
import Testing

/// `CatalogProber`'s periodic Codex usage refresh (#275), apart from the rest of the suite (type body length).
extension CodexHistoryTests {
    func refreshProber(
        _ rig: Rig, accounts: AccountStore, cache: any HostCaching, enabled: Bool = true, interval: Duration? = nil,
        timeout: Duration = TestTiming.beyondTheTimeLimit, clock: any Clock<Duration> = ContinuousClock(),
        now: @escaping @Sendable () -> Date = { ManagerFixture.now }, binaryPath: String? = nil
    ) -> CatalogProber {
        let fake = rig.fake
        let base = ["PATH": "/usr/bin:/bin", "HOME": rig.temp.url.path]
        return CatalogProber(
            enabled: enabled, timeout: timeout, registry: rig.registry, accounts: accounts, hostCache: cache,
            config: {
                var config = CatalogProbeTests.emptyConfig
                config.codexBinaryPath = binaryPath ?? fake.executable.path
                config.env = fake.environment
                return config
            },
            environment: { base }, home: rig.temp.url, now: now, clock: clock
        ).sibling(probing: rig.provider, scope: .everyAccountWhileAvailable, usageRefreshInterval: interval)
    }

    @Test(.timeLimit(.minutes(1)))
    func aUsageRefreshPassRecordsCodexUsageForDefaultAndStoredCodexAccountsOnly() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let accounts = try await accounts(rig)
        let work = try await accounts.create(label: "Codex work", provider: .codex)
        _ = try await accounts.create(label: "Claude work")
        let cache = RecordingHostCache()
        try rig.fake.enqueue(try Self.accountProbe(plan: "plus", used: 20))
        try rig.fake.enqueue(try Self.accountProbe(plan: "pro", used: 70))
        await refreshProber(rig, accounts: accounts, cache: cache).refreshUsageNow()
        #expect(rig.fake.launchPIDs().count == 2, "never Claude's account")
        let usage = await cache.usage
        #expect(usage.map(\.account) == [Account.systemID(for: .codex), work.id])
        #expect(usage.map { $0.fiveHour?.utilization } == [0.2, 0.7])
        #expect(await cache.plans.map(\.plan) == ["plus", "pro"])
        #expect(!usage.contains { $0.account == Account.defaultID })
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aUsageRefreshPassSkipsAnAccountNeedingSignInAndKeepsTheCatalog() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let accounts = try await accounts(rig)
        let stale = try await accounts.create(label: "Codex old", provider: .codex)
        _ = try await accounts.update(stale.id) { $0.needsReauth = true }
        let cache = RecordingHostCache()
        try rig.fake.enqueue(try Self.accountProbe(plan: "plus", used: 20))
        await refreshProber(rig, accounts: accounts, cache: cache).refreshUsageNow()
        #expect(rig.fake.launchPIDs().count == 1)
        #expect(await cache.usage.map(\.account) == [Account.systemID(for: .codex)])
        #expect(await cache.catalogRecords.isEmpty, "usage only: no catalog")
        #expect(await cache.commandRecords.isEmpty)
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailingProbeDoesNotStopLaterAccountsOrTheNextPass() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let accounts = try await accounts(rig)
        let work = try await accounts.create(label: "Codex work", provider: .codex)
        let cache = RecordingHostCache()
        let prober = refreshProber(rig, accounts: accounts, cache: cache)
        try rig.fake.enqueue(["#request initialize", "#exit 3"])
        try rig.fake.enqueue(try Self.accountProbe(plan: "pro", used: 50))
        await prober.refreshUsageNow()
        #expect(await cache.usage.map(\.account) == [work.id], "the default failed, the stored one went on")
        try rig.fake.enqueue(try Self.accountProbe(plan: "plus", used: 30))
        try rig.fake.enqueue(try Self.accountProbe(plan: "pro", used: 55))
        await prober.refreshUsageNow()
        #expect(await cache.usage.count == 3)
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func theRefreshLoopRepeatsAndStopsAtShutdown() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let cache = RecordingHostCache()
        for used in [10, 20, 30] { try rig.fake.enqueue(try Self.accountProbe(plan: "plus", used: used)) }
        // The loop on a manual clock, and no probe timeout a loaded machine can trip (#467: a startup probe answering past
        // its 10 s timeout recorded nothing, so the catalog count read 0; see the next test).
        let clock = ManualClock()
        let prober = refreshProber(rig, accounts: try await accounts(rig), cache: cache, interval: .seconds(60),
                                   timeout: .seconds(3600), clock: clock)
        await prober.startAtLaunch()
        await clock.waitForSleepers(1) // the startup pass is done once the loop sleeps
        #expect(await cache.catalogRecords.count == 1, "the startup pass records the catalog")
        #expect(await cache.usage.count == 1)
        for pass in 2 ... 3 {
            clock.advance(by: .seconds(60))
            await clock.waitForSleepers(1)
            #expect(await cache.usage.count == pass)
        }
        await prober.shutdown()
        #expect(clock.sleeperCount == 0, "the loop ended")
        let launched = rig.fake.launchPIDs().count
        clock.advance(by: .seconds(600))
        #expect(rig.fake.launchPIDs().count == launched, "no probe after shutdown")
        #expect(await cache.usage.count == 3)
        #expect(await cache.catalogRecords.count == 1, "refresh passes never record the catalog")
        rig.expectEveryLaunchGone()
    }

    /// Why the loop test above failed under load (#467): the startup probe is bounded by the prober's timeout, and one
    /// answering past it records nothing, no catalog included; the refresh passes after it record usage only, so the old
    /// test's `usage >= 3` still held while the catalog count read 0.
    @Test(.timeLimit(.minutes(1)))
    func aStartupProbePastItsTimeoutRecordsNoCatalog() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let cache = RecordingHostCache()
        try rig.fake.enqueue(["#sleep 30"] + (try Self.accountProbe(plan: "plus", used: 10)))
        let clock = ManualClock()
        let prober = refreshProber(rig, accounts: try await accounts(rig), cache: cache, interval: .seconds(60),
                                   timeout: .milliseconds(200), clock: clock)
        await prober.startAtLaunch()
        await clock.waitForSleepers(1) // the startup pass gave up
        #expect(await cache.catalogRecords.isEmpty)
        #expect(await cache.usage.isEmpty)
        await prober.shutdown()
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aDisabledProberRunsNoRefreshLoop() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let cache = RecordingHostCache()
        try rig.fake.enqueue(try Self.accountProbe(plan: "plus", used: 10))
        let clock = ManualClock()
        let prober = refreshProber(rig, accounts: try await accounts(rig), cache: cache, enabled: false, interval: .milliseconds(10), clock: clock)
        await prober.startAtLaunch()
        await prober.shutdown() // waits for anything started
        #expect(clock.sleeperCount == 0, "no refresh loop")
        #expect(rig.fake.launchPIDs().isEmpty)
        #expect(await cache.usage.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aUsageRefreshPassProbesAtMostSixteenStoredAccounts() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let accounts = try await accounts(rig)
        for index in 0..<18 { _ = try await accounts.create(label: "Codex \(index)", provider: .codex) }
        let cache = RecordingHostCache()
        for _ in 0..<(1 + CatalogProber.maxStoredAccounts) { try rig.fake.enqueue(try Self.accountProbe(plan: "plus", used: 5)) }
        await refreshProber(rig, accounts: accounts, cache: cache).refreshUsageNow()
        #expect(rig.fake.launchPIDs().count == 1 + CatalogProber.maxStoredAccounts)
        #expect(await cache.usage.count == 1 + CatalogProber.maxStoredAccounts)
        rig.expectEveryLaunchGone()
    }
}
