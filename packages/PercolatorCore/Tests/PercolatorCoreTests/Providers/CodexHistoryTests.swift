import Foundation
import PercolatorProtocol
@testable import PercolatorCore
import Synchronization
import Testing

/// What the recorded `resume` run (launch 1: a short-lived reader resuming the thread and paging it, as readers did
/// before the real-Codex pass) and the other recordings hold, and builders for scenarios made in code from those
/// recorded items (fixtures are never edited): readers now `thread/read` (`read()`), never resume.
enum CodexRecorded {
    /// Launch 1 of `resume`: `initialize`, `initialized`, `thread/resume`, two pages of `thread/items/list`, then
    /// `thread/turns/list`, then a turn.
    static func readerLaunch() throws -> [String] { try FakeCodex.scenario("resume", launch: 1) }

    /// `initialize`, its answer, `initialized`.
    static func preamble() throws -> [String] { Array(try readerLaunch().prefix(3)) }

    /// `thread/read {threadId}` and its answer: the recorded resume's thread with the model and effort a metadata read
    /// reports on it, `notLoaded` (no process holds it). Built from the recording: a reader never resumes (0.165.0
    /// refuses a second writer), and the recording predates that finding.
    static func read() throws -> [String] {
        ["#request thread/read", answer("thread/read", try readResult())]
    }

    static func readResult() throws -> JSONValue {
        let resumed = try #require(try answers("thread/resume").first?["result"])
        let thread = try #require(resumed["thread"])
        return .object(["thread": with(thread, [
            "model": resumed["model"] ?? .null, "reasoningEffort": resumed["reasoningEffort"] ?? .null,
            "status": .object(["type": .string("notLoaded")]),
        ])])
    }

    /// An error answer to the last `method` request with Codex's JSON-RPC `code`.
    static func refusal(_ method: String, _ message: String, code: Int) -> String {
        refusal(method, message).replacingOccurrences(of: "-32600", with: "\(code)")
    }

    /// The recorded answers to `method` in launch 1, decoded (their id placeholder read as 0).
    static func answers(_ method: String) throws -> [JSONValue] {
        try readerLaunch().filter { $0.contains("@ID:\(method)@") }.map {
            try JSONDecoder().decode(JSONValue.self, from: Data($0.replacingOccurrences(of: "@ID:\(method)@", with: "0").utf8))
        }
    }

    /// Every item entry of the two recorded pages, newest first.
    static func entries() throws -> [JSONValue] {
        try answers("thread/items/list").flatMap { $0["result"]?["data"]?.arrayValue ?? [] }
    }

    static let thread = "01a193b7-e60f-78a3-8e1e-4affa8ca2d6e"

    /// A recorded entry's item of `type` (the first, newest first).
    static func item(_ type: String) throws -> JSONValue {
        try #require(try entries().compactMap { $0["item"] }.first { $0["type"] == .string(type) })
    }

    /// `value` (an object) with `changes` applied.
    static func with(_ value: JSONValue, _ changes: [String: JSONValue]) -> JSONValue {
        var object = value.objectValue ?? [:]
        for (key, change) in changes { object[key] = change }
        return .object(object)
    }

    static func page(_ data: [JSONValue], next: String? = nil, backwards: String? = nil) -> JSONValue {
        .object(["data": .array(data), "nextCursor": next.map(JSONValue.string) ?? .null, "backwardsCursor": backwards.map(JSONValue.string) ?? .null])
    }

    /// The answer to the last `method` request (`FakeCodex`'s `@ID:<method>@`).
    static func answer(_ method: String, _ result: JSONValue) -> String {
        line(["id": .string("__ID__"), "result": result]).replacingOccurrences(of: #""__ID__""#, with: "@ID:\(method)@")
    }

    /// An error answer to the last `method` request.
    static func refusal(_ method: String, _ message: String) -> String {
        line(["id": .string("__ID__"), "error": .object(["code": .number(-32_600), "message": .string(message)])])
            .replacingOccurrences(of: #""__ID__""#, with: "@ID:\(method)@")
    }

    /// The answer a `#serve` step gives (`@ID@`).
    static func served(_ result: JSONValue) -> String {
        line(["id": .string("__ID__"), "result": result]).replacingOccurrences(of: #""__ID__""#, with: "@ID@")
    }

    private static func line(_ object: [String: JSONValue]) -> String {
        String(decoding: CodexWire.line(.object(object)).dropLast(), as: UTF8.self)
    }
}

/// `CodexProvider`'s short-lived app-server reads, against `FakeCodex`: the thread check and the catalog probe.
@Suite(.timeLimit(.minutes(1))) struct CodexHistoryTests {
    typealias Recorded = CodexRecorded

    struct Rig {
        let temp: TempDir
        let fake: FakeCodex
        let registry = ProcessGroupRegistry()
        var provider = CodexProvider.patient

        init(timeout: Duration = TestTiming.beyondTheTimeLimit) throws {
            temp = try TempDir()
            fake = try FakeCodex.make(in: temp.url)
            provider.historyTimeout = timeout
        }

        var context: HistoryContext {
            HistoryContext(
                workspace: temp.url, environment: fake.environment, config: CatalogProbeTests.emptyConfig, registry: registry, binary: fake.executable
            )
        }

        func requests(_ method: String) -> [JSONValue] {
            fake.stdinMessages().filter { $0["method"] == .string(method) }.compactMap { $0["params"] }
        }

        func expectEveryLaunchGone() {
            for index in fake.launchPIDs().indices { #expect(fake.launchHasExited(index), "launch \(index) still runs") }
            #expect(registry.live.isEmpty)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aThreadCodexCantReadHasNoHistoryAndIsGone() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        // What 0.165.0 answers a metadata read of a thread it has no rollout for.
        let refused = try Recorded.preamble() + ["#request thread/read", Recorded.refusal("thread/read", "thread not loaded: \(Recorded.thread)")]
        try rig.fake.enqueue(refused)
        try rig.fake.enqueue(refused)
        #expect(await !rig.provider.hasConversation(Recorded.thread, context: rig.context, searchAllFolders: true))
        #expect(!rig.fake.sentMethods().contains("thread/resume"))
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aThreadTheShortLivedServerCanReadIsKeptWithoutResumingIt() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.enqueue(try Recorded.preamble() + Recorded.read())
        #expect(await rig.provider.hasConversation(Recorded.thread, context: rig.context, searchAllFolders: false))
        // A resume here would fail while the agent's idle server or a TUI holds the thread ("already has an active writer").
        #expect(rig.fake.sentMethods() == ["initialize", "initialized", "thread/read"])
        #expect(rig.requests("thread/read") == [.object(["threadId": .string(Recorded.thread)])])
        #expect(rig.fake.launches() == [["app-server", "--listen", "stdio://"]])
        #expect(rig.fake.launchDirectories().map(CodexDaemonTests.resolved) == [CodexDaemonTests.resolved(rig.temp.url.path)])
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aCheckThatTimesOutKeepsTheThreadAndItsProcessIsKilled() async throws {
        let rig = try Rig(timeout: .milliseconds(300))
        defer { rig.temp.remove() }
        try rig.fake.enqueue(try Recorded.preamble() + ["#request thread/read", "#hang"])
        #expect(await rig.provider.hasConversation(Recorded.thread, context: rig.context, searchAllFolders: true), "it may still be live")
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aCodexExitingDuringTheCheckMeansTheThreadIsGone() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.enqueue(try Recorded.preamble() + ["#request thread/read", "#exit 1"])
        #expect(await !rig.provider.hasConversation(Recorded.thread, context: rig.context, searchAllFolders: true))
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aCheckWhoseServerCantStartOrInitializeKeepsTheThread() async throws {
        let rig = try Rig(timeout: .milliseconds(300))
        defer { rig.temp.remove() }
        // Exits before answering `initialize`, then never answers it.
        try rig.fake.enqueue(["#exit 1"])
        try rig.fake.enqueue(["#read", "#hang"])
        #expect(await rig.provider.hasConversation(Recorded.thread, context: rig.context, searchAllFolders: true))
        #expect(await rig.provider.hasConversation(Recorded.thread, context: rig.context, searchAllFolders: true))
        #expect(!rig.fake.sentMethods().contains("thread/read"))
        // No binary to check with: the launch says so itself.
        var context = rig.context
        context.binary = nil
        #expect(await rig.provider.hasConversation(Recorded.thread, context: context, searchAllFolders: true))
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func anInvalidIDChecksNothingAndSpawnsNothing() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        #expect(await !rig.provider.hasConversation("-h", context: rig.context, searchAllFolders: true))
        #expect(rig.fake.launchPIDs().isEmpty)
    }

    // MARK: Catalog probe

    func probe(_ rig: Rig, timeout: Duration = .seconds(10)) async -> CatalogProbeResult? {
        let configuration = rig.provider.probeConfiguration(
            binary: rig.fake.executable, config: CatalogProbeTests.emptyConfig, baseEnvironment: rig.fake.environment, accountOverlay: [:], home: rig.temp.url
        )
        return await rig.provider.probe(configuration, timeout: timeout, registry: rig.registry)
    }

    @Test(.timeLimit(.minutes(1)))
    func theProbeReadsThePlanUsageAndModelsAsRecorded() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.enqueue(fixture: "catalog")
        let result = try #require(await probe(rig))
        #expect(rig.fake.sentMethods() == ["initialize", "initialized", "model/list", "account/read", "account/rateLimits/read", "config/read"])
        #expect(result.cliDefaults == AgentSettings(permissionMode: "auto"), "an unread config leaves model and effort unknown")
        #expect(result.plan == "plus")
        #expect(result.planRead)
        #expect(result.usage == ProbedUsage(
            fiveHour: UsageWindow(utilization: 0.04, resetsAt: Date(timeIntervalSince1970: 1_793_497_394), durationMinutes: 300),
            sevenDay: UsageWindow(utilization: 0.02, resetsAt: Date(timeIntervalSince1970: 1_794_001_235), durationMinutes: 10_080)
        ))
        #expect(result.commands.isEmpty)
        #expect(result.models.count == 8)
        #expect(result.models.first == ModelInfo(
            value: "gpt-6.1-sol", resolvedModel: "gpt-6.1-sol", displayName: "GPT-6.1-Sol",
            description: result.models.first?.description, effortLevels: ["low", "medium", "high", "xhigh", "max", "ultra"]
        ))
        #expect(result.models.first?.description?.isEmpty == false)
        #expect(result.models.first { $0.value == "gpt-6-luna" }?.effortLevels == ["low", "medium", "high", "xhigh", "max"])
        #expect(rig.fake.launchDirectories().map(CodexDaemonTests.resolved) == [CodexDaemonTests.resolved(rig.temp.url.path)])
        rig.expectEveryLaunchGone()
    }

    /// #668: `config.toml`'s model and effort, else the default model and its default effort; the mode is what Percolator passes.
    @Test(.timeLimit(.minutes(1)))
    func theProbeReadsTheCLIDefaults() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let model = Recorded.with(Self.visibleModel, ["defaultReasoningEffort": .string("medium")])
        func script(config: String) throws -> [String] {
            try Recorded.preamble() + ["#request model/list", Recorded.answer("model/list", Recorded.page([model]))]
                + Self.accountReads()
                + ["#request config/read", Recorded.answer("config/read", try CodexAccountClientTests.object(config))]
        }
        try rig.fake.enqueue(try script(config: #"{"config":{"model":null,"model_reasoning_effort":null,"approval_policy":"never"}}"#))
        #expect(await probe(rig)?.cliDefaults == AgentSettings(model: "gpt-x", effort: "medium", permissionMode: "auto"))
        try rig.fake.enqueue(try script(config: #"{"config":{"model":"gpt-y","model_reasoning_effort":"high"}}"#))
        #expect(await probe(rig)?.cliDefaults == AgentSettings(model: "gpt-y", effort: "high", permissionMode: "auto"))
        rig.expectEveryLaunchGone()
    }

    @Test func theCLIDefaultsFileFollowsCodexHome() {
        let provider = CodexProvider()
        #expect(provider.cliDefaultsFiles(environment: ["HOME": "/h"]).map(\.path) == ["/h/.codex/config.toml"])
        #expect(provider.cliDefaultsFiles(environment: ["HOME": "/h", "CODEX_HOME": "/c"]).map(\.path) == ["/c/config.toml"])
    }

    @Test(.timeLimit(.minutes(1)))
    func hiddenModelsAreSkippedAndTheDefaultComesFirst() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let recorded = try #require(try CodexFixtures.lines("catalog").compactMap(\.message).first { (($0["result"] as? [String: Any])?["data"]) != nil })
        let page = try JSONDecoder().decode(JSONValue.self, from: JSONSerialization.data(withJSONObject: recorded))["result"]
        var models = try #require(page?["data"]?.arrayValue)
        models[1] = Recorded.with(models[1], ["hidden": .bool(true)])
        models[0] = Recorded.with(models[0], ["isDefault": .bool(false)])
        models[2] = Recorded.with(models[2], ["isDefault": .bool(true)])
        try rig.fake.enqueue(try Recorded.preamble() + [
            "#request model/list", Recorded.answer("model/list", Recorded.page(Array(models.prefix(4)), next: "more")),
            "#request model/list", Recorded.answer("model/list", Recorded.page(Array(models.dropFirst(4)))),
        ] + Self.accountReads())
        let result = try #require(await probe(rig))
        let ids = models.compactMap { $0["id"]?.stringValue }
        #expect(!result.models.map(\.value).contains(ids[1]), "hidden")
        #expect(result.models.first?.value == ids[2], "the default first")
        #expect(result.models.count == 7)
        #expect(rig.requests("model/list").map { $0["cursor"]?.stringValue } == [nil, "more"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aProbeCodexRefusesOrThatCantStartIsNil() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.enqueue(try Recorded.preamble() + ["#request model/list", Recorded.refusal("model/list", "nope")] + Self.refusedAccountReads())
        #expect(await probe(rig) == nil)
        try rig.fake.enqueue(["#request initialize", "#exit 3"])
        #expect(await probe(rig) == nil)
        rig.expectEveryLaunchGone()
    }

    /// Each part stands alone: a refused catalog still reports the plan and usage, refused account reads still the
    /// catalog (a plan that couldn't be read isn't "no plan").
    @Test(.timeLimit(.minutes(1)))
    func aProbeKeepsWhatItCouldRead() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.enqueue(try Recorded.preamble() + ["#request model/list", Recorded.refusal("model/list", "nope")] + Self.accountReads(plan: "pro", used: 60))
        let noModels = try #require(await probe(rig))
        #expect(noModels.models.isEmpty)
        #expect(noModels.plan == "pro" && noModels.planRead)
        #expect(noModels.usage?.fiveHour?.utilization == 0.6)

        try rig.fake.enqueue(try Recorded.preamble() + [
            "#request model/list", Recorded.answer("model/list", Recorded.page([Self.visibleModel])),
        ] + Self.refusedAccountReads())
        let modelsOnly = try #require(await probe(rig))
        #expect(modelsOnly.models.map(\.value) == ["gpt-x"])
        #expect(modelsOnly.plan == nil && !modelsOnly.planRead)
        #expect(modelsOnly.usage == nil)

        // Signed out: no plan read (a stored one stays), no usage.
        try rig.fake.enqueue(try Recorded.preamble() + [
            "#request model/list", Recorded.answer("model/list", Recorded.page([Self.visibleModel])),
            "#request account/read", Recorded.answer("account/read", try CodexAccountClientTests.object(#"{"account":null}"#)),
            "#request account/rateLimits/read", Recorded.refusal("account/rateLimits/read", "not signed in"),
        ])
        let signedOut = try #require(await probe(rig))
        #expect(signedOut.plan == nil && !signedOut.planRead, "a signed-out account keeps the plan it had")
        #expect(signedOut.usage == nil)
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aProbeListingNoVisibleModelAndNoAccountIsNilAndRecordsNothing() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let hidden: JSONValue = .object(["id": .string("secret"), "model": .string("secret"), "displayName": .string("Secret"), "hidden": .bool(true)])
        let empty = try Recorded.preamble() + ["#request model/list", Recorded.answer("model/list", Recorded.page([hidden]))] + Self.refusedAccountReads()
        try rig.fake.enqueue(empty)
        try rig.fake.enqueue(empty)
        #expect(await probe(rig) == nil)
        let cache = RecordingHostCache()
        await prober(rig, accounts: try await accounts(rig), cache: cache).probeAll()
        #expect(await cache.catalogRecords.isEmpty, "a stored catalog is never replaced with nothing")
        #expect(await cache.plans.isEmpty)
        #expect(await cache.usage.isEmpty)
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aProbeThatTimesOutIsNilAndItsProcessIsKilled() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.enqueue(try Recorded.preamble() + ["#request model/list", "#hang"])
        let started = ContinuousClock.now
        #expect(await probe(rig, timeout: .milliseconds(300)) == nil)
        #expect(ContinuousClock.now - started < .seconds(28))
        rig.expectEveryLaunchGone()
    }

    // MARK: The Codex prober

    func prober(_ rig: Rig, accounts: AccountStore, cache: any HostCaching) -> CatalogProber {
        let fake = rig.fake
        let base = ["PATH": "/usr/bin:/bin", "HOME": rig.temp.url.path]
        // As the daemon makes it: a sibling of the accounts provider's prober.
        return CatalogProber(
            enabled: true, timeout: .seconds(10), registry: rig.registry, accounts: accounts, hostCache: cache,
            config: {
                var config = CatalogProbeTests.emptyConfig
                config.codexBinaryPath = fake.executable.path
                config.env = fake.environment
                return config
            },
            environment: { base }, home: rig.temp.url, now: { ManagerFixture.now }
        ).sibling(probing: rig.provider, scope: .everyAccountWhileAvailable)
    }

    func accounts(_ rig: Rig) async throws -> AccountStore {
        let claudeHome = rig.temp.url.appending(path: "claude-home", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: claudeHome, withIntermediateDirectories: true)
        let store = AccountStore(
            root: rig.temp.url.appending(path: "accounts", directoryHint: .isDirectory),
            database: try testDatabase(in: rig.temp.url), sharedClaudeDirectory: claudeHome, sharedClaudeJSON: rig.temp.url.appending(path: "claude.json"), sharedCodexDirectory: rig.temp.url.appending(path: "codex-home", directoryHint: .isDirectory)
        )
        await store.load()
        return store
    }

    static let visibleModel: JSONValue = .object([
        "id": .string("gpt-x"), "model": .string("gpt-x"), "displayName": .string("GPT X"), "hidden": .bool(false), "isDefault": .bool(true),
    ])

    /// `account/read` signed in on `plan`, then `account/rateLimits/read` with a five-hour window `used` percent full.
    static func accountReads(plan: String = "plus", used: Int = 4) throws -> [String] {
        [
            "#request account/read",
            Recorded.answer("account/read", try CodexAccountClientTests.object(
                #"{"account":{"type":"chatgpt","email":"w@example.com","planType":"\#(plan)"},"requiresOpenaiAuth":true}"#
            )),
            "#request account/rateLimits/read",
            Recorded.answer("account/rateLimits/read", try CodexAccountClientTests.object(
                #"{"rateLimits":{"primary":{"usedPercent":\#(used),"windowDurationMins":300}}}"#
            )),
        ]
    }

    static func refusedAccountReads() -> [String] {
        [
            "#request account/read", Recorded.refusal("account/read", "nope"),
            "#request account/rateLimits/read", Recorded.refusal("account/rateLimits/read", "nope"),
        ]
    }

    /// One stored account's probe: its plan and usage, and one model.
    static func accountProbe(plan: String, used: Int) throws -> [String] {
        try Recorded.preamble() + [
            "#request model/list", Recorded.answer("model/list", Recorded.page([visibleModel])),
        ] + accountReads(plan: plan, used: used)
    }

    @Test(.timeLimit(.minutes(1)))
    func theCodexProberProbesTheDefaultThenEachCodexAccount() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let accounts = try await accounts(rig)
        let work = try await accounts.create(label: "Codex work", provider: .codex)
        _ = try await accounts.create(label: "Claude work")
        let stale = try await accounts.create(label: "Codex old", provider: .codex)
        _ = try await accounts.update(stale.id) { $0.needsReauth = true }
        let cache = RecordingHostCache()
        try rig.fake.enqueue(fixture: "catalog")
        try rig.fake.enqueue(try Self.accountProbe(plan: "pro", used: 60))
        let prober = prober(rig, accounts: accounts, cache: cache)
        await prober.probeAll()

        #expect(rig.fake.launchPIDs().count == 2, "the default, then the Codex account; never Claude's or one needing a sign-in")
        let workHome = await accounts.credentialDirectory(work.id).path
        #expect(rig.fake.launchCodexHomes() == [await accounts.systemDirectory(.codex).path, workHome])
        let records = await cache.catalogRecords
        #expect(records.map(\.provider) == [.codex], "the catalog once, from the default account")
        #expect(records.first?.models.count == 8)
        let codexSystem = Account.systemID(for: .codex)
        let plans = await cache.plans
        #expect(plans.map(\.account) == [codexSystem, work.id])
        #expect(plans.map(\.plan) == ["plus", "pro"])
        let usage = await cache.usage
        #expect(usage.map(\.account) == [codexSystem, work.id])
        #expect(usage.first?.fiveHour == UsageWindow(utilization: 0.04, resetsAt: Date(timeIntervalSince1970: 1_793_497_394), durationMinutes: 300))
        #expect(usage.first?.sevenDay?.durationMinutes == 10_080)
        #expect(usage.last?.fiveHour?.utilization == 0.6)
        #expect(!plans.contains { $0.account == Account.defaultID } && !usage.contains { $0.account == Account.defaultID }, "Claude's default is never touched")
        #expect(await cache.commandRecords.isEmpty)
        #expect(await cache.detailRecords.isEmpty, "Codex lists no slash commands, so no details either")
        #expect(await !prober.probe("x"))
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func theCodexProberProbesACodexAccountAfterItsSignInButNeverAClaudeOne() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let accounts = try await accounts(rig)
        let work = try await accounts.create(label: "Codex work", provider: .codex)
        let claude = try await accounts.create(label: "Claude work")
        let cache = RecordingHostCache()
        try rig.fake.enqueue(try Self.accountProbe(plan: "pro", used: 10))
        let prober = prober(rig, accounts: accounts, cache: cache)
        #expect(await !prober.probe(claude.id))
        #expect(rig.fake.launchPIDs().isEmpty)
        #expect(await prober.probe(work.id))
        #expect(await cache.plans.map(\.account) == [work.id])
        #expect(await cache.usage.map(\.account) == [work.id])
        // No catalog stored yet: the stored account's is taken.
        #expect(await cache.catalogRecords.map(\.provider) == [.codex])
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func theCodexProberSkipsAnUnavailableCodex() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.withoutAppServer()
        let cache = RecordingHostCache()
        await prober(rig, accounts: try await accounts(rig), cache: cache).probeAll()
        #expect(rig.fake.launchPIDs().isEmpty)
        #expect(await cache.catalogRecords.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedCodexProbeLeavesTheCatalogUntouched() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.enqueue(try Recorded.preamble() + ["#request model/list", Recorded.refusal("model/list", "nope")] + Self.refusedAccountReads())
        let cache = RecordingHostCache()
        await prober(rig, accounts: try await accounts(rig), cache: cache).probeAll()
        #expect(await cache.catalogRecords.isEmpty)
        #expect(await cache.plans.isEmpty)
        #expect(await cache.usage.isEmpty)
    }
}
