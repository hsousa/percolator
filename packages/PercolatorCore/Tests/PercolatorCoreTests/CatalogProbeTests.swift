import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorStore
import Synchronization
import Testing
@testable import PercolatorCore

/// The token-free startup probe of Claude's `initialize`: one process per account, the request alone on its stdin, and
/// the process always gone afterwards.
@Suite(.timeLimit(.minutes(1))) struct CatalogProbeTests {
    static let opus = ModelInfo(value: "opus", resolvedModel: "claude-opus-5-5", displayName: "Opus", effortLevels: ["low", "high"])
    static let initializeLine = #"{"request":{"subtype":"initialize"},"request_id":"percolator-ctl-1","type":"control_request"}"#
    static let usageLine = #"{"request":{"skip_behaviors":true,"subtype":"get_usage"},"request_id":"percolator-ctl-2","type":"control_request"}"#
    static let settingsLine = #"{"request":{"subtype":"get_settings"},"request_id":"percolator-ctl-3","type":"control_request"}"#
    static let usageAnswer = #"{"session":{},"subscription_type":"team","rate_limits_available":true,"rate_limits":{"five_hour":{"utilization":42.5,"resets_at":"2026-11-04T23:00:00.000000+00:00"},"seven_day":{"utilization":7,"resets_at":"2026-11-09T10:00:00Z"}}}"#
    // swiftlint:disable:next force_try
    static let emptyConfig = ResolvedConfig(try! JSONDecoder().decode(PercolatorConfig.self, from: Data("{}".utf8)))

    struct Rig {
        let temp: TempDir
        let fake: FakeClaude
        let registry = ProcessGroupRegistry()

        init() throws {
            temp = try TempDir()
            fake = try FakeClaude.make(in: temp.url)
        }

        /// On a `ManualClock` by default (#404): never advanced, so no probe here ends at its timeout on a loaded machine;
        /// the timeout tests advance theirs.
        func probe(timeout: Duration = .seconds(10), clock: any Clock<Duration> = ManualClock()) -> CatalogProbe {
            CatalogProbe(timeout: timeout, registry: registry, clock: clock)
        }

        var configuration: ProcessConfiguration {
            CatalogProbe.configuration(
                binary: fake.executable, config: CatalogProbeTests.emptyConfig, baseEnvironment: ["PATH": "/usr/bin:/bin", "HOME": temp.url.path].merging(fake.environment) { _, new in new },
                accountOverlay: [:], home: temp.url
            )
        }
    }

    static func isGone(_ pid: pid_t) -> Bool {
        kill(pid, 0) == -1 && errno == ESRCH
    }

    /// The fake's single launch has ended.
    static func expectLaunchedOnceAndGone(_ fake: FakeClaude) throws {
        let pids = fake.launchPIDs()
        #expect(pids.count == 1)
        let pid = try #require(pids.first)
        #expect(isGone(pid))
    }

    // MARK: The adapter

    static func payload(_ json: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
    }

    @Test func thePlanIsTheTrimmedSubscriptionTypeOrNil() throws {
        #expect(ClaudeAdapter.plan(fromInitialize: try Self.payload(#"{"account":{"subscriptionType":" Claude Pro\n"}}"#)) == "Claude Pro")
        #expect(ClaudeAdapter.plan(fromInitialize: try Self.payload(#"{"models":[]}"#)) == nil)
        #expect(ClaudeAdapter.plan(fromInitialize: try Self.payload(#"{"account":{"subscriptionType":"   "}}"#)) == nil)
        #expect(ClaudeAdapter.plan(fromInitialize: try Self.payload(#"{"account":{"subscriptionType":5}}"#)) == nil)
        #expect(ClaudeAdapter.plan(fromInitialize: try Self.payload(#"{"account":"Claude Pro"}"#)) == nil)
        let exact = String(repeating: "p", count: AccountUsage.maxPlanLength)
        #expect(ClaudeAdapter.plan(fromInitialize: try Self.payload(#"{"account":{"subscriptionType":"\#(exact)"}}"#)) == exact)
        #expect(ClaudeAdapter.plan(fromInitialize: try Self.payload(#"{"account":{"subscriptionType":"\#(exact)p"}}"#)) == nil)
    }

    @Test func thePlanLosesControlAndBidiCharactersBeforeItsLengthCheck() throws {
        let hostile = #"{"account":{"subscriptionType":"‮Claude\u0007 Pro‏"}}"#
        #expect(ClaudeAdapter.plan(fromInitialize: try Self.payload(hostile)) == "Claude Pro")
        #expect(ClaudeAdapter.plan(fromInitialize: try Self.payload(#"{"account":{"subscriptionType":"‮\u0001"}}"#)) == nil)
        // 64 bytes of text plus marks fits once the marks are gone.
        let exact = String(repeating: "p", count: AccountUsage.maxPlanLength)
        #expect(ClaudeAdapter.plan(fromInitialize: try Self.payload(#"{"account":{"subscriptionType":"⁦\#(exact)⁩"}}"#)) == exact)
    }

    @Test func getUsageWindowsAreFractionsWithTheirResetsAndFixedLengths() throws {
        let usage = try #require(ClaudeAdapter.usage(fromGetUsage: try Self.payload(Self.usageAnswer)))
        #expect(usage.fiveHour == UsageWindow(
            utilization: 0.425, resetsAt: Date(timeIntervalSince1970: 1_793_833_200), durationMinutes: ClaudeAdapter.fiveHourMinutes
        ))
        #expect(usage.sevenDay?.utilization == 0.07)
        #expect(usage.sevenDay?.resetsAt == Date(timeIntervalSince1970: 1_794_218_400))
        #expect(usage.sevenDay?.durationMinutes == ClaudeAdapter.sevenDayMinutes)
    }

    @Test func getUsageWithoutWindowsIsNilAndHostileValuesAreTamed() throws {
        #expect(ClaudeAdapter.usage(fromGetUsage: try Self.payload(#"{"rate_limits":null,"rate_limits_available":true}"#)) == nil)
        #expect(ClaudeAdapter.usage(fromGetUsage: try Self.payload(#"{"rate_limits_available":false}"#)) == nil)
        #expect(ClaudeAdapter.usage(fromGetUsage: try Self.payload(#"{"rate_limits":{"five_hour":null,"seven_day":{"utilization":null}}}"#)) == nil)
        #expect(ClaudeAdapter.usage(fromGetUsage: try Self.payload(#"{"rate_limits":"x"}"#)) == nil)
        let clamped = ClaudeAdapter.usage(fromGetUsage: try Self.payload(#"{"rate_limits":{"five_hour":{"utilization":250,"resets_at":"soon"},"seven_day":{"utilization":-3}}}"#))
        #expect(clamped?.fiveHour?.utilization == 1)
        #expect(clamped?.fiveHour?.resetsAt == nil)
        #expect(clamped?.sevenDay?.utilization == 0)
        #expect(ClaudeAdapter.usage(fromGetUsage: try Self.payload(#"{"rate_limits":{"seven_day":{"utilization":10}}}"#))?.fiveHour == nil)
    }

    private static func modelScoped(_ entries: String) throws -> ProbedUsage? {
        ClaudeAdapter.usage(fromGetUsage: try payload(#"{"rate_limits":{"model_scoped":\#(entries)}}"#))
    }

    @Test func getUsageModelScopedEntriesBecomeSevenDayWindows() throws {
        let entries = #"[{"display_name":"Sonnet","utilization":30,"resets_at":"2026-11-09T10:00:00Z"},{"display_name":"Opus","utilization":250}]"#
        let usage = try #require(try Self.modelScoped(entries))
        #expect(usage.fiveHour == nil && usage.sevenDay == nil)
        #expect(usage.modelWeekly == [
            ModelUsageWindow(name: "Sonnet", window: UsageWindow(
                utilization: 0.3, resetsAt: Date(timeIntervalSince1970: 1_794_218_400), durationMinutes: ClaudeAdapter.sevenDayMinutes
            )),
            ModelUsageWindow(name: "Opus", window: UsageWindow(utilization: 1, resetsAt: nil, durationMinutes: 10080)),
        ])
    }

    @Test func getUsageModelScopedAbsentIsUnknownAndEmptyIsEmpty() throws {
        let plain = try #require(ClaudeAdapter.usage(fromGetUsage: try Self.payload(Self.usageAnswer)))
        #expect(plain.modelWeekly == nil)
        #expect(try Self.modelScoped("[]")?.modelWeekly == [])
        // Not an array: unknown, and with no windows nothing to return.
        #expect(try Self.modelScoped(#""x""#) == nil)
        #expect(try Self.modelScoped("null") == nil)
        let withWindow = ClaudeAdapter.usage(fromGetUsage: try Self.payload(#"{"rate_limits":{"seven_day":{"utilization":1},"model_scoped":{}}}"#))
        #expect(withWindow?.modelWeekly == nil)
    }

    @Test func getUsageModelScopedDropsUnusableEntries() throws {
        let long = String(repeating: "n", count: AccountUsage.maxModelNameLength + 1)
        let entries = #"""
        [{"utilization":10},{"display_name":"  ","utilization":10},{"display_name":"NoUtil"},{"display_name":"Nul","utilization":null},
         "text",7,null,{"display_name":5,"utilization":1},{"display_name":"\#(long)","utilization":10},
         {"display_name":"‮Bi\u0007di‏","utilization":20},{"display_name":"Keep","utilization":5}]
        """#
        let usage = try #require(try Self.modelScoped(entries))
        #expect(usage.modelWeekly?.map(\.name) == ["Bidi", "Keep"])
        let allBad = try #require(try Self.modelScoped(#"[{"utilization":1},"x"]"#))
        #expect(allBad.modelWeekly == [])
    }

    @Test func getUsageModelScopedIsCapped() throws {
        let entries = (0..<40).map { #"{"display_name":"M\#($0)","utilization":\#($0)}"# }.joined(separator: ",")
        let usage = try #require(try Self.modelScoped("[\(entries)]"))
        #expect(usage.modelWeekly?.count == AccountUsage.maxModelWindows)
        #expect(usage.modelWeekly?.first?.name == "M0")
    }

    @Test func theProbeSwitchIsAlwaysOnInReleaseAndOffInDebugOnlyForZero() {
        #expect(CatalogProbeSwitch.isEnabled(environment: [:], debug: false))
        #expect(CatalogProbeSwitch.isEnabled(environment: ["PERCOLATOR_CATALOG_PROBE": "0"], debug: false))
        #expect(CatalogProbeSwitch.isEnabled(environment: [:], debug: true))
        #expect(!CatalogProbeSwitch.isEnabled(environment: ["PERCOLATOR_CATALOG_PROBE": "0"], debug: true))
        #expect(CatalogProbeSwitch.isEnabled(environment: ["PERCOLATOR_CATALOG_PROBE": "1"], debug: true))
        #expect(CatalogProbeSwitch.isEnabled(environment: ["PERCOLATOR_CATALOG_PROBE": ""], debug: true))
    }

    // MARK: One probe

    @Test(.timeLimit(.minutes(1)))
    func aProbeReturnsTheModelsAndPlanAndLeavesNoProcess() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let details: [SlashCommandDetail] = [.init(name: "ptr:issue", description: "Work an issue", argumentHint: "<n>")]
        try r.fake.enqueue([
            "#control " + FakeLine.initializeResponse(models: [Self.opus], mode: "default", plan: "Claude Pro", commands: ["compact", "ptr:issue"], details: details),
            "#control " + Self.usageAnswer,
        ])
        let result = await r.probe().run(r.configuration)
        #expect(result == CatalogProbeResult(
            models: [Self.opus], plan: "Claude Pro", commands: ["compact", "ptr:issue"], commandDetails: [.init(name: "compact")] + details,
            usage: ClaudeAdapter.usage(fromGetUsage: try Self.payload(Self.usageAnswer)),
            cliDefaults: AgentSettings(permissionMode: "default")
        ))
        #expect(result?.usage?.fiveHour?.utilization == 0.425)
        #expect(r.fake.stdinLines() == [Self.initializeLine, Self.usageLine, Self.settingsLine])
        #expect(r.fake.launches() == [ClaudeLaunch.streamArguments])
        #expect(r.fake.launchDirectories() == [r.temp.url.canonicalized.path])
        try Self.expectLaunchedOnceAndGone(r.fake)
        #expect(r.registry.live.isEmpty)
    }

    /// #668: what Claude applies with no flag (`get_settings` `applied`, `initialize` `current_permission_mode`) is the
    /// CLI default, whatever its settings file says.
    @Test(.timeLimit(.minutes(1)))
    func aProbeReadsWhatClaudeAppliesWithoutFlags() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.fake.enqueue([
            "#control " + FakeLine.initializeResponse(models: [Self.opus], mode: "auto", plan: "Claude Pro"),
            "#control " + Self.usageAnswer,
            "#control " + FakeLine.settingsResponse(model: "claude-opus-5-5", effort: "medium"),
        ])
        let result = await r.probe().run(r.configuration)
        #expect(result?.cliDefaults == AgentSettings(model: "claude-opus-5-5", effort: "medium", permissionMode: "auto"))
        #expect(r.fake.stdinLines() == [Self.initializeLine, Self.usageLine, Self.settingsLine])
        try Self.expectLaunchedOnceAndGone(r.fake)
    }

    /// A refused `get_settings` leaves model and effort unknown; the mode `initialize` named still counts. A hostile
    /// value is dropped.
    @Test(.timeLimit(.minutes(1)))
    func aRefusedOrHostileSettingsAnswerIsUnknown() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.fake.enqueue([
            "#control " + FakeLine.initializeResponse(models: [Self.opus], mode: "plan", plan: "Claude Pro"),
            "#control-error usage unavailable",
            "#control-error no settings",
        ])
        #expect(await r.probe().run(r.configuration)?.cliDefaults == AgentSettings(permissionMode: "plan"))
        try r.fake.enqueue([
            "#control " + FakeLine.initializeResponse(models: [Self.opus], mode: "yolo\u{7}", plan: "Claude Pro"),
            "#control-error usage unavailable",
            "#control " + FakeLine.settingsResponse(model: "-x\u{7}", effort: "ultra"),
        ])
        #expect(await r.probe().run(r.configuration)?.cliDefaults == AgentSettings())
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedUsageKeepsTheCatalogAndPlanWithoutUsage() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.fake.enqueue([
            "#control " + FakeLine.initializeResponse(models: [Self.opus], mode: "default", plan: "Claude Pro"),
            "#control-error Request failed with status code 429",
        ])
        let result = await r.probe().run(r.configuration)
        #expect(result?.models == [Self.opus])
        #expect(result?.plan == "Claude Pro")
        #expect(result?.usage == nil)
        try Self.expectLaunchedOnceAndGone(r.fake)
        #expect(r.registry.live.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aNullRateLimitsAnswerIsNoUsage() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.fake.enqueue([
            "#control " + FakeLine.initializeResponse(models: [Self.opus], mode: "default", plan: "Claude Pro"),
            "#control " + #"{"rate_limits_available":true,"rate_limits":null}"#,
        ])
        let result = await r.probe().run(r.configuration)
        #expect(result?.plan == "Claude Pro")
        #expect(result?.usage == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSilentUsageAnswerTimesOutButKeepsTheCatalog() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.fake.enqueue([
            "#control " + FakeLine.initializeResponse(models: [Self.opus], mode: "default", plan: "Claude Pro"),
            "#control-silent",
        ])
        let clock = ManualClock()
        async let probed = r.probe(timeout: .seconds(2), clock: clock).run(r.configuration)
        // `get_usage` is written after `initialize`'s timer is cancelled: the one sleeper from then on is `get_usage`'s.
        #expect(await waitFor { r.fake.stdinLines() == [Self.initializeLine, Self.usageLine] })
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(2))
        let result = await probed
        #expect(result?.models == [Self.opus])
        #expect(result?.usage == nil)
        try Self.expectLaunchedOnceAndGone(r.fake)
        #expect(r.registry.live.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSilentClaudeTimesOutAndIsEnded() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.fake.enqueue(["#control-silent"])
        // The timeout fires once the request reached the fake: a probe that ignored it would wait for stdin to close, i.e.
        // into the time limit.
        let clock = ManualClock()
        async let probed = r.probe(timeout: .seconds(1), clock: clock).run(r.configuration)
        #expect(await waitFor { r.fake.stdinLines() == [Self.initializeLine] }, "the request reached it")
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(1))
        #expect(await probed == nil)
        #expect(r.fake.stdinLines() == [Self.initializeLine], "the request went unanswered")
        try Self.expectLaunchedOnceAndGone(r.fake)
        #expect(r.registry.live.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func anErrorAnswerIsNil() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.fake.enqueue(["#control-error not signed in"])
        #expect(await r.probe().run(r.configuration) == nil)
        try Self.expectLaunchedOnceAndGone(r.fake)
    }

    @Test(.timeLimit(.minutes(1)))
    func aClaudeThatExitsAtOnceIsNil() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.fake.enqueue(["#exit 3"])
        // The clock is never advanced: only the exit can end the probe before the time limit.
        #expect(await r.probe().run(r.configuration) == nil)
        try Self.expectLaunchedOnceAndGone(r.fake)
    }

    @Test(.timeLimit(.minutes(1)))
    func aMissingBinaryIsNil() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        var configuration = r.configuration
        configuration.executable = r.temp.url.appending(path: "no-such-claude")
        #expect(await r.probe().run(configuration) == nil)
        #expect(r.fake.launchPIDs().isEmpty)
    }

    // MARK: The prober

    /// A probe launch answering `initialize` with `response` and refusing `get_usage` (as a 429 does), so it ends on its
    /// answers, never at the timeout (#404: a `get_usage` left unanswered cost each probe its whole 10 s timeout).
    static func answered(_ response: String) -> [String] {
        ["#control " + response, "#control-error usage unavailable"]
    }

    /// The probe timeout is far past the time limit (#404): every scenario here ends on its answers or exit, so a wrong
    /// wait runs into the time limit instead of a loaded machine running into the timeout.
    func prober(
        _ r: Rig, accounts: AccountStore, cache: any HostCaching, enabled: Bool = true, binaryPath: String? = nil,
        cliDefaults: (@Sendable (ProviderID, AgentSettings) async -> Void)? = nil
    ) -> CatalogProber {
        let fake = r.fake
        let base = ["PATH": "/usr/bin:/bin", "HOME": r.temp.url.path]
        return CatalogProber(
            enabled: enabled, timeout: .seconds(3600), registry: r.registry, accounts: accounts, hostCache: cache,
            config: {
                var config = CatalogProbeTests.emptyConfig
                config.claudeBinaryPath = binaryPath ?? fake.executable.path
                config.env = fake.environment
                return config
            },
            environment: { base }, home: r.temp.url, now: { ManagerFixture.now }, cliDefaults: cliDefaults
        )
    }

    func accounts(_ r: Rig) async throws -> AccountStore {
        let claudeHome = r.temp.url.appending(path: "claude-home", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: claudeHome, withIntermediateDirectories: true)
        let store = AccountStore(
            root: r.temp.url.appending(path: "accounts", directoryHint: .isDirectory), database: try testDatabase(in: r.temp.url),
            sharedClaudeDirectory: claudeHome, sharedClaudeJSON: r.temp.url.appending(path: "claude.json"), sharedCodexDirectory: r.temp.url.appending(path: "codex-home", directoryHint: .isDirectory)
        )
        await store.load()
        return store
    }

    @Test(.timeLimit(.minutes(1)))
    func theStartupProbeCoversDefaultThenEachSignedInAccountUnderItsOverlay() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let accounts = try await accounts(r)
        let work = try await accounts.create(label: "Work")
        let stale = try await accounts.create(label: "Stale")
        _ = try await accounts.update(stale.id) { $0.needsReauth = true }
        let cache = RecordingHostCache()
        try r.fake.enqueue(Self.answered(FakeLine.initializeResponse(models: [Self.opus], mode: "default", plan: "Claude Pro")))
        try r.fake.enqueue(Self.answered(FakeLine.initializeResponse(models: [Self.opus], mode: "default", plan: "Claude Max")))
        await prober(r, accounts: accounts, cache: cache).probeAll()

        #expect(r.fake.launchPIDs().count == 2, "the needsReauth account is skipped")
        let environments = r.fake.launchEnvironments()
        #expect(environments.first == (try await AccountEnvironment.overlay(for: nil, store: accounts)), "System: its own home (ADR 0054)")
        #expect(environments.last?[AccountEnvironment.configVariable] == (await accounts.configDirectory(work.id)).path)
        #expect(await cache.catalogs == [[Self.opus]], "a stored account never replaces the default account's catalog")
        #expect(await cache.plans.map(\.plan) == ["Claude Pro", "Claude Max"])
        #expect(await cache.plans.map(\.account) == [Account.defaultID, work.id])
        for pid in r.fake.launchPIDs() { #expect(Self.isGone(pid)) }
    }

    /// #668: the default account's answer (no account overlay: what a plain `claude` uses) is the host's CLI default; a
    /// stored account's isn't.
    @Test(.timeLimit(.minutes(1)))
    func theDefaultAccountsAppliedSettingsAreTheCLIDefault() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let accounts = try await accounts(r)
        _ = try await accounts.create(label: "Work")
        let recorded = CLIDefaultsRecorder()
        try r.fake.enqueue([
            "#control " + FakeLine.initializeResponse(models: [Self.opus], mode: "auto", plan: "Claude Pro"),
            "#control-error usage unavailable",
            "#control " + FakeLine.settingsResponse(model: "claude-opus-5-5", effort: "medium"),
        ])
        try r.fake.enqueue([
            "#control " + FakeLine.initializeResponse(models: [Self.opus], mode: "plan", plan: "Claude Max"),
            "#control-error usage unavailable",
            "#control " + FakeLine.settingsResponse(model: "claude-haiku-5-5", effort: "low"),
        ])
        await prober(r, accounts: accounts, cache: RecordingHostCache(), cliDefaults: { recorded.add($0, $1) }).probeAll()
        #expect(r.fake.launchPIDs().count == 2)
        #expect(recorded.all == [CLIDefaultsRecorder.Entry(provider: .claude, settings: AgentSettings(model: "claude-opus-5-5", effort: "medium", permissionMode: "auto"))])
    }

    /// A CLI settings file edit re-probes the default account (#668), through the daemon's probers.
    @Test(.timeLimit(.minutes(1)))
    func aReprobeAsksTheDefaultAccountAgain() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let recorded = CLIDefaultsRecorder()
        try r.fake.enqueue([
            "#control " + FakeLine.initializeResponse(models: [Self.opus], mode: "auto", plan: "Claude Pro"),
            "#control-error usage unavailable",
            "#control " + FakeLine.settingsResponse(model: "claude-sonnet-5-5", effort: "high"),
        ])
        let store = try await accounts(r)
        let prober = prober(r, accounts: store, cache: RecordingHostCache(), cliDefaults: { recorded.add($0, $1) })
        await DaemonProbers(accounts: prober, accountsProvider: .claude, providers: AgentProviders([ClaudeProvider()])).reprobeDefaults()
        #expect(await waitFor { recorded.all.count == 1 })
        #expect(recorded.all.first?.settings == AgentSettings(model: "claude-sonnet-5-5", effort: "high", permissionMode: "auto"))
        #expect(r.fake.launchEnvironments() == [try await AccountEnvironment.overlay(for: nil, store: store)], "System: its own home (ADR 0054)")
        await prober.shutdown()
    }

    @Test(.timeLimit(.minutes(1)))
    func theClaudeProberSkipsAnotherProvidersAccounts() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let accounts = try await accounts(r)
        let codex = try await accounts.create(label: "Codex work", provider: .codex)
        let work = try await accounts.create(label: "Work")
        let cache = RecordingHostCache()
        try r.fake.enqueue(Self.answered(FakeLine.initializeResponse(models: [Self.opus], mode: "default", plan: "Claude Pro")))
        try r.fake.enqueue(Self.answered(FakeLine.initializeResponse(models: [Self.opus], mode: "default", plan: "Claude Max")))
        let prober = prober(r, accounts: accounts, cache: cache)
        await prober.probeAll()

        #expect(r.fake.launchPIDs().count == 2, "default and the Claude account; never the Codex one")
        #expect(await cache.plans.map(\.account) == [Account.defaultID, work.id])
        // A sign-in probe of the Codex account through Claude's prober starts nothing.
        #expect(await !prober.probe(codex.id))
        #expect(r.fake.launchPIDs().count == 2)
        #expect(await !FileManager.default.fileExists(atPath: accounts.credentialDirectory(codex.id).appending(path: "config").path))
    }

    @Test(.timeLimit(.minutes(1)))
    func atMostSixteenStoredAccountsAreProbed() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let accounts = try await accounts(r)
        for index in 0..<(CatalogProber.maxStoredAccounts + 2) { _ = try await accounts.create(label: "A\(index)") }
        // Every launch exits at once: cheap, and still counted.
        for _ in 0..<(CatalogProber.maxStoredAccounts + 3) { try r.fake.enqueue(["#exit 0"]) }
        await prober(r, accounts: accounts, cache: RecordingHostCache()).probeAll()
        #expect(r.fake.launchPIDs().count == 1 + CatalogProber.maxStoredAccounts)
    }

    @Test(.timeLimit(.minutes(1)))
    func noClaudeSkipsTheStartupProbe() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let accounts = try await accounts(r)
        let missing = r.temp.url.appending(path: "no-such-claude").path
        await prober(r, accounts: accounts, cache: RecordingHostCache(), binaryPath: missing).probeAll()
        #expect(r.fake.launchPIDs().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aDisabledProberNeverStartsAProcess() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let accounts = try await accounts(r)
        try r.fake.enqueue(Self.answered(FakeLine.initializeResponse(models: [Self.opus], mode: "default")))
        let prober = prober(r, accounts: accounts, cache: RecordingHostCache(), enabled: false)
        await prober.startAtLaunch()
        await prober.probeAfterSignIn(Account.defaultID)
        try await Task.sleep(for: .milliseconds(300))
        await prober.shutdown()
        #expect(r.fake.launchPIDs().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aProbeAfterSignInRecordsThatAccountsPlan() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let accounts = try await accounts(r)
        let work = try await accounts.create(label: "Work")
        let cache = RecordingHostCache()
        try r.fake.enqueue(Self.answered(FakeLine.initializeResponse(models: [Self.opus], mode: "default", plan: "Claude Team")))
        let prober = prober(r, accounts: accounts, cache: cache)
        await prober.probeAfterSignIn(work.id)
        #expect(await TerminalProbe.eventually { await cache.plans.count == 1 })
        #expect(await cache.plans.map(\.account) == [work.id])
        await prober.shutdown()
        #expect(r.fake.launchPIDs().count == 1)
    }

    static let sonnet = ModelInfo(value: "sonnet", displayName: "Sonnet")

    @Test(.timeLimit(.minutes(1)))
    func aStoredAccountsCatalogIsRecordedOnlyWhileTheCacheHasNone() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let accounts = try await accounts(r)
        let work = try await accounts.create(label: "Work")
        // Default gives no answer: the stored account's catalog is the only one, so it is kept.
        let cache = RecordingHostCache()
        try r.fake.enqueue(["#exit 1"])
        try r.fake.enqueue(Self.answered(FakeLine.initializeResponse(models: [Self.sonnet], mode: "default", plan: "Claude Max")))
        await prober(r, accounts: accounts, cache: cache).probeAll()
        #expect(await cache.catalogs == [[Self.sonnet]])
        #expect(await cache.plans.map(\.account) == [work.id])

        // A sign-in probe with a catalog already stored records the plan alone.
        let stocked = RecordingHostCache()
        await stocked.setStoredCatalog(true)
        try r.fake.enqueue(Self.answered(FakeLine.initializeResponse(models: [Self.sonnet], mode: "default", plan: "Claude Pro")))
        #expect(await prober(r, accounts: accounts, cache: stocked).probe(work.id))
        #expect(await stocked.catalogs.isEmpty)
        #expect(await stocked.plans.map(\.plan) == ["Claude Pro"])

        // The default account's catalog always replaces the stored one.
        try r.fake.enqueue(Self.answered(FakeLine.initializeResponse(models: [Self.opus], mode: "default")))
        #expect(await prober(r, accounts: accounts, cache: stocked).probe(Account.defaultID))
        #expect(await stocked.catalogs == [[Self.opus]])
    }

    @Test(.timeLimit(.minutes(1)))
    func theDefaultAccountsCommandsAreRecordedAndAStoredAccountsOnlyWhileNoneIsStored() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let accounts = try await accounts(r)
        let work = try await accounts.create(label: "Work")
        let cache = RecordingHostCache()
        try r.fake.enqueue(Self.answered(FakeLine.initializeResponse(models: [Self.opus], mode: "default", commands: ["compact"])))
        try r.fake.enqueue(Self.answered(FakeLine.initializeResponse(models: [Self.opus], mode: "default", commands: ["review"])))
        await prober(r, accounts: accounts, cache: cache).probeAll()
        // Default recorded its list; the stored account's was ignored because one was stored by then.
        #expect(await cache.commandLists == [["compact"]])

        // A stored account's probe with none stored records its list; with one stored it does not.
        let empty = RecordingHostCache()
        try r.fake.enqueue(Self.answered(FakeLine.initializeResponse(models: [Self.opus], mode: "default", commands: ["review"])))
        #expect(await prober(r, accounts: accounts, cache: empty).probe(work.id))
        #expect(await empty.commandLists == [["review"]])
        let stocked = RecordingHostCache()
        await stocked.setStoredCommands(true)
        try r.fake.enqueue(Self.answered(FakeLine.initializeResponse(models: [Self.opus], mode: "default", commands: ["review"])))
        #expect(await prober(r, accounts: accounts, cache: stocked).probe(work.id))
        #expect(await stocked.commandLists.isEmpty)
        // The default account's list always replaces.
        try r.fake.enqueue(Self.answered(FakeLine.initializeResponse(models: [Self.opus], mode: "default", commands: ["init"])))
        #expect(await prober(r, accounts: accounts, cache: stocked).probe(Account.defaultID))
        #expect(await stocked.commandLists == [["init"]])
    }

    @Test(.timeLimit(.minutes(1)))
    func theProbeRecordsDetailsAlongsideItsCommands() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let accounts = try await accounts(r)
        let work = try await accounts.create(label: "Work")
        let cache = RecordingHostCache()
        try r.fake.enqueue([
            "#control " + FakeLine.initializeResponse(models: [Self.opus], mode: "default", commands: ["compact"], details: [.init(name: "compact", description: "Compact")]),
            "#control-error usage unavailable",
        ])
        #expect(await prober(r, accounts: accounts, cache: cache).probe(Account.defaultID))
        #expect(await cache.detailRecords.map(\.provider) == [.claude])
        #expect(await cache.detailRecords.map(\.details) == [[.init(name: "compact", description: "Compact")]])
        // A stored account's probe while commands are stored records neither.
        let stocked = RecordingHostCache()
        await stocked.setStoredCommands(true)
        try r.fake.enqueue([
            "#control " + FakeLine.initializeResponse(models: [Self.opus], mode: "default", commands: ["review"], details: [.init(name: "review", description: "R")]),
            "#control-error usage unavailable",
        ])
        #expect(await prober(r, accounts: accounts, cache: stocked).probe(work.id))
        #expect(await stocked.detailRecords.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aProbesDetailsReachTheStateButNotTheStoredCache() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let accounts = try await accounts(r)
        let paths = PercolatorPaths(root: r.temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createDirectories()
        let state = StateStore(paths: paths, hub: EventHub())
        let database = try testDatabase(in: paths.root)
        let cache = HostCacheStore(database: database, state: state)
        await cache.load()
        try r.fake.enqueue([
            "#control " + FakeLine.initializeResponse(
                models: [Self.opus], mode: "default", commands: ["compact", "ptr:issue"], details: [.init(name: "ptr:issue", argumentHint: "<n>")]
            ),
            "#control-error usage unavailable",
        ])
        #expect(await prober(r, accounts: accounts, cache: cache).probe(Account.defaultID))
        #expect(await state.snapshot.slashCommandDetails == [.claude: [.init(name: "ptr:issue", argumentHint: "<n>")]])
        #expect(await state.snapshot.claudeSlashCommands == ["compact", "ptr:issue"])
        let stored = try database.entities(.hostCache).map { String(decoding: $0.json, as: UTF8.self) }.joined()
        #expect(stored.contains("ptr:issue"))
        #expect(!stored.contains("<n>") && !stored.contains("argumentHint"))
    }

    @Test(.timeLimit(.minutes(1)))
    func anEmptyCommandListRecordsNothingInTheRealCache() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let accounts = try await accounts(r)
        let paths = PercolatorPaths(root: r.temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createDirectories()
        let hub = EventHub()
        let state = StateStore(paths: paths, hub: hub)
        let cache = HostCacheStore(database: try testDatabase(in: paths.root), state: state)
        await cache.load()
        await cache.recordSlashCommands(["compact"], provider: .claude)
        try r.fake.enqueue(Self.answered(FakeLine.initializeResponse(models: [Self.opus], mode: "default")))
        #expect(await prober(r, accounts: accounts, cache: cache).probe(Account.defaultID))
        #expect(await state.snapshot.claudeSlashCommands == ["compact"])
    }

    @Test(.timeLimit(.minutes(1)))
    func anAnswerWithoutAPlanClearsTheStoredOne() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        let accounts = try await accounts(r)
        let paths = PercolatorPaths(root: r.temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createDirectories()
        let state = StateStore(paths: paths, hub: EventHub())
        let cache = HostCacheStore(database: try testDatabase(in: paths.root), state: state)
        await cache.load()
        await cache.recordPlan("Claude Pro", account: Account.defaultID, at: ManagerFixture.now)
        try r.fake.enqueue(Self.answered(FakeLine.initializeResponse(models: [Self.opus], mode: "default")))
        #expect(await prober(r, accounts: accounts, cache: cache).probe(Account.defaultID))
        #expect(await state.snapshot.usage[Account.defaultID] == nil, "a plan-only entry goes with its plan")
        #expect(await state.snapshot.claudeModelCatalog == [Self.opus])
    }

    // MARK: The daemon

    struct DaemonRig {
        let temp: TempDir
        let fake: FakeClaude
        let paths: PercolatorPaths
        let environment: [String: String]

        init() throws {
            temp = try TempDir()
            fake = try FakeClaude.make(in: temp.url)
            paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
            try paths.createRoot()
            try Data(#"{"claude": {"binaryPath": "\#(fake.executable.path)"}}"#.utf8).write(to: paths.configFile)
            environment = fake.environment.merging(["PATH": "/usr/bin:/bin", "HOME": temp.url.path]) { _, new in new }
        }

        func daemon(catalogProbe: Bool, probeTimeout: Duration = .seconds(3600), systemAccountStatus: Bool = false) async throws -> Daemon {
            let environment = environment
            return try await Daemon(
                paths: paths, version: "test", environment: { environment }, terminalShell: nil, registry: ProcessGroupRegistry(),
                catalogProbe: catalogProbe, catalogProbeTimeout: probeTimeout, systemAccountStatus: systemAccountStatus
            )
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aProbedModelScopedListReachesTheWelcomeSnapshot() async throws {
        let r = try DaemonRig()
        defer { r.temp.remove() }
        let answer = #"{"rate_limits_available":true,"rate_limits":{"seven_day":{"utilization":7},"model_scoped":[{"display_name":"Sonnet","utilization":30,"resets_at":"2026-11-09T10:00:00Z"}]}}"#
        try r.fake.enqueue([
            "#control " + FakeLine.initializeResponse(models: [Self.opus], mode: "default", plan: "Claude Pro"),
            "#control " + answer,
        ])
        let daemon = try await r.daemon(catalogProbe: true)
        try await daemon.start()
        let socket = r.paths.socket
        let expected = [ModelUsageWindow(
            name: "Sonnet",
            window: UsageWindow(utilization: 0.3, resetsAt: Date(timeIntervalSince1970: 1_794_218_400), durationMinutes: ClaudeAdapter.sevenDayMinutes)
        )]
        let probed = await TerminalProbe.eventually {
            guard let (client, welcome) = try? await DaemonClient.connect(socketPath: socket, clientKind: .test) else { return false }
            await client.close()
            return welcome.snapshot.usage[Account.defaultID]?.modelWeekly == expected
        }
        await daemon.stop()
        #expect(probed)
    }

    @Test(.timeLimit(.minutes(1)))
    func aDaemonWithTheProbeOnHasTheCatalogAndDefaultPlanBeforeAnyTurn() async throws {
        let r = try DaemonRig()
        defer { r.temp.remove() }
        try r.fake.enqueue(Self.answered(FakeLine.initializeResponse(models: [Self.opus], mode: "default", plan: "Claude Pro")))
        let daemon = try await r.daemon(catalogProbe: true)
        try await daemon.start()
        // A fresh client's Welcome, once the probe has recorded both.
        let socket = r.paths.socket
        let probed = await TerminalProbe.eventually {
            guard let (client, welcome) = try? await DaemonClient.connect(socketPath: socket, clientKind: .test) else { return false }
            await client.close()
            return welcome.snapshot.claudeModelCatalog == [Self.opus] && welcome.snapshot.usage[Account.defaultID]?.plan == "Claude Pro"
        }
        await daemon.stop()
        #expect(probed)
        #expect(r.fake.launchPIDs().count == 1 && r.fake.launchPIDs().allSatisfy(Self.isGone))
        #expect(r.fake.launches() == [ClaudeLaunch.streamArguments])
        #expect(r.fake.launchDirectories() == [r.paths.root.canonicalized.path])
    }

    /// A sign-in is probed by its account's provider's prober (the routing `AccountService.onSignedIn` calls): a Codex
    /// account by Codex's (under its `CODEX_HOME`), never by Claude's; Claude's by Claude's.
    @Test(.timeLimit(.minutes(1)))
    func aDaemonProbesASignInWithItsAccountsProvidersProber() async throws {
        let r = try DaemonRig()
        defer { r.temp.remove() }
        let codex = try FakeCodex.make(in: r.temp.url)
        try Data(#"""
        {"claude": {"binaryPath": "\#(r.fake.executable.path)"}, "codex": {"binaryPath": "\#(codex.executable.path)"},
         "env": {"FAKE_CLAUDE_DIR": "\#(r.fake.directory.path)", "FAKE_CODEX_DIR": "\#(codex.directory.path)"}}
        """#.utf8).write(to: r.paths.configFile)
        let database = try testDatabase(in: r.paths.root)
        let store = AccountStore(
            root: r.paths.accountsRoot, database: database, sharedClaudeDirectory: r.temp.url.appending(path: "claude-home", directoryHint: .isDirectory),
            sharedClaudeJSON: r.temp.url.appending(path: "claude.json"),
            sharedCodexDirectory: r.temp.url.appending(path: "codex-home", directoryHint: .isDirectory)
        )
        await store.load()
        let work = try await store.create(label: "Codex work", provider: .codex)
        let codexHome = await store.credentialDirectory(work.id).path
        try database.close()
        let daemon = try await r.daemon(catalogProbe: true)

        // Claude's prober never takes a Codex account.
        await daemon.probeAfterSignIn(work.id, provider: .claude)
        try codex.enqueue(try CodexHistoryTests.accountProbe(plan: "pro", used: 10))
        await daemon.probeAfterSignIn(work.id, provider: .codex)
        #expect(await TerminalProbe.eventually { codex.launchPIDs().count == 1 && codex.launchHasExited(0) })
        #expect(codex.launchCodexHomes() == [codexHome])
        #expect(r.fake.launchPIDs().isEmpty, "Claude never ran for the Codex account")

        try r.fake.enqueue(Self.answered(FakeLine.initializeResponse(models: [Self.opus], mode: "default", plan: "Claude Pro")))
        await daemon.probeAfterSignIn(Account.defaultID, provider: .claude)
        #expect(await TerminalProbe.eventually { r.fake.launchPIDs().count == 1 })
        #expect(codex.launchPIDs().count == 1)
        await daemon.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aDaemonWithTheProbeOffStartsNoClaude() async throws {
        let r = try DaemonRig()
        defer { r.temp.remove() }
        try r.fake.enqueue(Self.answered(FakeLine.initializeResponse(models: [Self.opus], mode: "default", plan: "Claude Pro")))
        let daemon = try await r.daemon(catalogProbe: false)
        try await daemon.start()
        let (client, welcome) = try await DaemonClient.connect(socketPath: r.paths.socket, clientKind: .test)
        await client.close()
        try await Task.sleep(for: .milliseconds(500))
        await daemon.stop()
        #expect(welcome.snapshot.claudeModelCatalog.isEmpty)
        #expect(r.fake.launchPIDs().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: r.fake.directory.appending(path: "pid.log").path))
    }

    /// With the switch on, `start` reads the System account's sign-in state in the background (`claude auth status` in the
    /// person's own environment) and it reaches a fresh client's Welcome.
    @Test(.timeLimit(.minutes(1)))
    func aDaemonWithTheSystemStatusOnShowsWhoTheSystemAccountIsSignedInAs() async throws {
        let r = try DaemonRig()
        defer { r.temp.remove() }
        try r.fake.enqueue([#"{"loggedIn":true,"email":"me@x.com","orgName":"Org","subscriptionType":"max"}"#, "#exit 0"])
        let daemon = try await r.daemon(catalogProbe: false, systemAccountStatus: true)
        try await daemon.start()
        let socket = r.paths.socket
        let shown = await TerminalProbe.eventually {
            guard let (client, welcome) = try? await DaemonClient.connect(socketPath: socket, clientKind: .test) else { return false }
            await client.close()
            return welcome.snapshot.accounts.first { $0.id == Account.defaultID }?.email == "me@x.com"
        }
        await daemon.stop()
        #expect(shown)
        #expect(r.fake.launches() == [["auth", "status", "--json"]])
    }

    @Test(.timeLimit(.minutes(1)))
    func aSuccessfulSignInOnADaemonWithTheProbeOnProbesThatAccount() async throws {
        let r = try DaemonRig()
        defer { r.temp.remove() }
        // The account exists before the start but needs a sign-in, so the startup probe skips it.
        let database = try testDatabase(in: r.paths.root)
        let stored = AccountStore(
            root: r.paths.accountsRoot, database: database, sharedClaudeDirectory: r.temp.url.appending(path: "claude-home", directoryHint: .isDirectory),
            sharedClaudeJSON: r.temp.url.appending(path: "claude.json"), sharedCodexDirectory: r.temp.url.appending(path: "codex-home", directoryHint: .isDirectory)
        )
        await stored.load()
        let work = try await stored.create(label: "Work")
        _ = try await stored.update(work.id) { $0.needsReauth = true }
        try database.close()
        // Launch 1: the startup probe of the default account.
        try r.fake.enqueue(Self.answered(FakeLine.initializeResponse(models: [Self.opus], mode: "default", plan: "Claude Pro")))
        let daemon = try await r.daemon(catalogProbe: true)
        try await daemon.start()
        #expect(await TerminalProbe.eventually { r.fake.launchPIDs().count == 1 && r.fake.launchPIDs().allSatisfy(Self.isGone) })
        let (client, _) = try await DaemonClient.connect(socketPath: r.paths.socket, clientKind: .test)
        // Launch 2: the sign-in; 3: the refresh's `claude auth status` (fails, so the config file is read); 4: the probe.
        try r.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        try r.fake.enqueue(["#exit 1"])
        try r.fake.enqueue(Self.answered(FakeLine.initializeResponse(models: [Self.opus], mode: "default", plan: "Claude Team")))
        guard case .accountLoginURL = try await client.request(.accountLogin(AccountLoginParams(accountID: work.id, isNewAccount: false))) else {
            Issue.record("expected a sign-in link"); await client.close(); await daemon.stop(); return
        }
        try r.fake.touch("done")
        let socket = r.paths.socket
        let probed = await TerminalProbe.eventually {
            guard let (fresh, welcome) = try? await DaemonClient.connect(socketPath: socket, clientKind: .test) else { return false }
            await fresh.close()
            return welcome.snapshot.usage[work.id]?.plan == "Claude Team"
        }
        await client.close()
        await daemon.stop()
        #expect(probed)
        let launches = r.fake.launches()
        #expect(launches.count == 4, "\(launches)")
        #expect(launches.last == ClaudeLaunch.streamArguments)
        let config = r.fake.launchEnvironments().last?[AccountEnvironment.configVariable] ?? ""
        #expect(config.hasSuffix("/claude/\(work.id)/config"), "the probe ran under the account's overlay: \(config)")
        #expect(r.fake.launchPIDs().allSatisfy(Self.isGone))
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppingTheDaemonKillsAProbeInFlight() async throws {
        let r = try DaemonRig()
        defer { r.temp.remove() }
        // Silent, deaf to SIGTERM and not ending when its stdin closes (a foreground `sleep` that ignores SIGTERM too):
        // only the SIGKILL a cancelled probe escalates to ends it.
        try r.fake.enqueue(["#ignoreterm", "#control-silent", "#sleep 600"])
        // Without the cancellation the stop waits out this probe timeout (45 s), past the bound below; the bound leaves a
        // loaded machine 40 s, and the timeout keeps a broken cancel inside the time limit instead of hanging the run.
        let daemon = try await r.daemon(catalogProbe: true, probeTimeout: .seconds(45))
        try await daemon.start()
        #expect(await TerminalProbe.eventually { r.fake.stdinLines().count == 1 })
        let pid = try #require(r.fake.launchPIDs().first)
        #expect(!Self.isGone(pid))
        let started = ContinuousClock.now
        await daemon.stop()
        #expect(ContinuousClock.now - started < .seconds(40))
        #expect(Self.isGone(pid))
    }
}

/// The CLI defaults a prober handed on (#668), in order.
final class CLIDefaultsRecorder: Sendable {
    struct Entry: Equatable, Sendable {
        var provider: ProviderID
        var settings: AgentSettings
    }

    private let entries = Mutex<[Entry]>([])
    var all: [Entry] { entries.withLock { $0 } }
    func add(_ provider: ProviderID, _ settings: AgentSettings) { entries.withLock { $0.append(Entry(provider: provider, settings: settings)) } }
}
