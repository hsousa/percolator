import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Forwards to a cache that exists only once the fixture's state store does.
actor LateHostCache: HostCaching {
    private var inner: HostCacheStore?

    func set(_ cache: HostCacheStore) { inner = cache }

    func recordUsage(_ fiveHour: UsageWindow?, _ sevenDay: UsageWindow?, modelWeekly: [ModelUsageWindow]?, account: AccountID, at date: Date) async {
        await inner?.recordUsage(fiveHour, sevenDay, modelWeekly: modelWeekly, account: account, at: date)
    }

    func usageUpdatedAt(account: AccountID) async -> Date? {
        await inner?.usageUpdatedAt(account: account)
    }

    func recordCatalog(_ models: [ModelInfo], provider: ProviderID) async {
        await inner?.recordCatalog(models, provider: provider)
    }

    func hasCatalog(provider: ProviderID) async -> Bool {
        await inner?.hasCatalog(provider: provider) ?? false
    }

    func recordSlashCommands(_ names: [String], provider: ProviderID) async {
        await inner?.recordSlashCommands(names, provider: provider)
    }

    func hasSlashCommands(provider: ProviderID) async -> Bool {
        await inner?.hasSlashCommands(provider: provider) ?? false
    }

    func recordSlashCommandDetails(_ details: [SlashCommandDetail], provider: ProviderID) async {
        await inner?.recordSlashCommandDetails(details, provider: provider)
    }

    func recordSlashCommandUse(_ name: String, provider: ProviderID, at date: Date) async {
        await inner?.recordSlashCommandUse(name, provider: provider, at: date)
    }

    func recordPlan(_ plan: String?, account: AccountID, at date: Date) async {
        await inner?.recordPlan(plan, account: account, at: date)
    }

    func recordContextWindow(_ window: Int, model: String) async {
        await inner?.recordContextWindow(window, model: model)
    }

    func contextWindow(for model: String) async -> Int? {
        await inner?.contextWindow(for: model)
    }
}

@Suite(.timeLimit(.minutes(1))) struct HostCacheStoreTests {
    static let t0 = Date(timeIntervalSince1970: 1_792_000_000)
    static let t1 = Date(timeIntervalSince1970: 1_792_000_100)

    struct Rig {
        let temp: TempDir
        let paths: PercolatorPaths
        let hub: EventHub
        let state: StateStore
        let cache: HostCacheStore

        var file: URL { paths.claudeCacheFile }
    }

    func rig() throws -> Rig {
        let temp = try TempDir()
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()
        let hub = EventHub()
        let state = StateStore(paths: paths, hub: hub)
        return Rig(temp: temp, paths: paths, hub: hub, state: state, cache: HostCacheStore(url: paths.claudeCacheFile, state: state))
    }

    /// A second daemon life over the same home.
    func restarted(_ r: Rig) -> (StateStore, HostCacheStore, EventHub) {
        let hub = EventHub()
        let state = StateStore(paths: r.paths, hub: hub)
        return (state, HostCacheStore(url: r.file, state: state), hub)
    }

    func models(_ count: Int) -> [ModelInfo] {
        (0..<count).map { ModelInfo(value: "m\($0)", displayName: "Model \($0)") }
    }

    let five = UsageWindow(utilization: 0.25, resetsAt: Date(timeIntervalSince1970: 1_792_191_600))
    let seven = UsageWindow(utilization: 0.5)

    @Test func contextWindowsRecordLookUpExactlyAndPersist() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        await r.cache.recordContextWindow(200_000, model: "claude-opus-5")
        #expect(await r.cache.contextWindow(for: "claude-opus-5") == 200_000)
        // No suffix fallback: the 1M variant is not the base model.
        #expect(await r.cache.contextWindow(for: "claude-opus-5[1m]") == nil)
        #expect(await r.cache.contextWindow(for: "claude-haiku") == nil)
        await r.cache.recordContextWindow(1_000_000, model: "claude-opus-5[1m]")
        #expect(await r.cache.contextWindow(for: "claude-opus-5[1m]") == 1_000_000)
        #expect(await r.cache.contextWindow(for: "claude-opus-5") == 200_000)

        let (state, cache, _) = restarted(r)
        _ = state
        await cache.load()
        #expect(await cache.contextWindow(for: "claude-opus-5") == 200_000)
        #expect(await cache.contextWindow(for: "claude-opus-5[1m]") == 1_000_000)
    }

    @Test func aRepeatedWindowDoesNotWriteTheFileAgain() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        await r.cache.recordContextWindow(1000, model: "m")
        #expect(FileManager.default.fileExists(atPath: r.file.path))
        try FileManager.default.removeItem(at: r.file)
        await r.cache.recordContextWindow(1000, model: "m")
        #expect(!FileManager.default.fileExists(atPath: r.file.path))
        await r.cache.recordContextWindow(2000, model: "m")
        #expect(FileManager.default.fileExists(atPath: r.file.path))
    }

    @Test func anExistingModelCanBeUpdatedAtTheCap() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        for index in 0..<HostCacheStore.maxContextWindowModels { await r.cache.recordContextWindow(1000, model: "model-\(index)") }
        await r.cache.recordContextWindow(5000, model: "model-0")
        await r.cache.recordContextWindow(5000, model: "one-too-many")
        #expect(await r.cache.contextWindow(for: "model-0") == 5000)
        #expect(await r.cache.contextWindow(for: "one-too-many") == nil)
    }

    @Test func aWrongTypedContextWindowsMapLosesOnlyTheWindows() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        try Data(#"{"version":1,"usage":{},"modelCatalog":[{"value":"m","displayName":"M"}],"contextWindows":{"m":"big"}}"#.utf8).write(to: r.file)
        let issues = await r.cache.load()
        #expect(issues.isEmpty)
        #expect(await r.cache.contextWindow(for: "m") == nil)
        #expect(await r.cache.hasCatalog(provider: .claude))
    }

    @Test func hostileContextWindowsAreDroppedOnRecord() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        await r.cache.recordContextWindow(1000, model: String(repeating: "m", count: 129))
        await r.cache.recordContextWindow(0, model: "zero")
        await r.cache.recordContextWindow(-5, model: "negative")
        await r.cache.recordContextWindow(100_000_001, model: "huge")
        #expect(await r.cache.contextWindow(for: String(repeating: "m", count: 129)) == nil)
        for model in ["zero", "negative", "huge"] { #expect(await r.cache.contextWindow(for: model) == nil) }
        for index in 0..<70 { await r.cache.recordContextWindow(1000 + index, model: "model-\(index)") }
        var stored = 0
        for index in 0..<70 where await r.cache.contextWindow(for: "model-\(index)") != nil { stored += 1 }
        #expect(stored == HostCacheStore.maxContextWindowModels)
    }

    @Test func hostileContextWindowsInTheFileAreDroppedOnLoad() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        var windows = ["ok": 1000, "zero": 0, "negative": -1, "huge": 100_000_001, String(repeating: "k", count: 129): 5]
        for index in 0..<80 { windows["bulk-\(index)"] = 10 }
        try PercolatorJSON.encoder().encode(File(version: 1, usage: [:], modelCatalog: [], contextWindows: windows)).write(to: r.file)
        await r.cache.load()
        #expect(await r.cache.contextWindow(for: "bulk-0") == 10)
        for model in ["zero", "negative", "huge", String(repeating: "k", count: 129)] { #expect(await r.cache.contextWindow(for: model) == nil) }
        #expect(HostCacheStore.sanitized(windows: windows).count == HostCacheStore.maxContextWindowModels)
    }

    @Test func aFileWithoutContextWindowsStillLoads() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        try Data(#"{"version":1,"usage":{},"modelCatalog":[]}"#.utf8).write(to: r.file)
        let issues = await r.cache.load()
        #expect(issues.isEmpty)
        #expect(await r.cache.contextWindow(for: "x") == nil)
    }

    @Test func roundTripsThroughTheFileAndTheWelcomeSnapshot() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        await r.cache.recordUsage(five, seven, account: "work", at: Self.t0)
        await r.cache.recordCatalog(models(2), provider: .claude)

        let (state, cache, _) = restarted(r)
        let issues = await cache.load()
        #expect(issues.isEmpty)
        let welcome = await state.welcomeState().snapshot
        #expect(welcome.usage == ["work": AccountUsage(fiveHour: five, sevenDay: seven, updatedAt: Self.t0)])
        #expect(welcome.claudeModelCatalog == models(2))
    }

    @Test func aMissingFileIsEmptyWithoutAnIssue() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        #expect(await r.cache.load().isEmpty)
        let snapshot = await r.state.snapshot
        #expect(snapshot.usage.isEmpty && snapshot.claudeModelCatalog.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: r.file.path))
    }

    @Test func aCorruptFileStartsEmptyWithAnIssueAndIsLeftInPlaceUntilTheFirstWrite() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let corrupt = Data("{not json".utf8)
        try corrupt.write(to: r.file)
        let issues = await r.cache.load()
        #expect(issues.count == 1)
        #expect(issues.first?.file == r.file.path)
        #expect(await r.state.snapshot.usage.isEmpty)
        #expect(try Data(contentsOf: r.file) == corrupt)

        // The first write moves the unreadable file aside rather than destroying it.
        await r.cache.recordCatalog(models(1), provider: .claude)
        let names = try FileManager.default.contentsOfDirectory(atPath: r.temp.url.path)
        let aside = try #require(names.first { $0.hasPrefix("claude-cache.json.corrupt-") })
        #expect(try Data(contentsOf: r.temp.url.appending(path: aside)) == corrupt)
        let (state, cache, _) = restarted(r)
        #expect(await cache.load().isEmpty)
        #expect(await state.snapshot.claudeModelCatalog == models(1))
    }

    @Test func aNewerFileIsIgnoredAndNeverOverwritten() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let newer = Data(#"{"version": 99, "usage": {}, "modelCatalog": [], "future": true}"#.utf8)
        try newer.write(to: r.file)
        let issues = await r.cache.load()
        #expect(issues.count == 1)
        await r.cache.recordCatalog(models(1), provider: .claude)
        await r.cache.recordUsage(five, nil, account: "default", at: Self.t0)
        #expect(try Data(contentsOf: r.file) == newer)
        // Still served from memory.
        let snapshot = await r.state.snapshot
        #expect(snapshot.claudeModelCatalog == models(1))
        #expect(snapshot.usage["default"]?.fiveHour == five)
    }

    @Test func aHugeCatalogIsTruncatedOnLoadAndOnRecord() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let huge = File(version: 1, usage: [:], modelCatalog: models(HostCacheStore.maxModels + 200))
        try PercolatorJSON.encoder().encode(huge).write(to: r.file)
        await r.cache.load()
        #expect(await r.state.snapshot.claudeModelCatalog.count == HostCacheStore.maxModels)

        await r.cache.recordCatalog(models(HostCacheStore.maxModels + 5), provider: .claude)
        #expect(await r.state.snapshot.claudeModelCatalog == models(HostCacheStore.maxModels))
    }

    @Test func aHugeUsageMapIsTruncatedOnLoad() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        var usage: [AccountID: AccountUsage] = [:]
        for index in 0..<(HostCacheStore.maxAccounts + 50) { usage["a\(index)"] = AccountUsage(fiveHour: five, updatedAt: Self.t0) }
        try PercolatorJSON.encoder().encode(File(version: 1, usage: usage, modelCatalog: [])).write(to: r.file)
        await r.cache.load()
        #expect(await r.state.snapshot.usage.count == HostCacheStore.maxAccounts)
    }

    @Test func usageForTwoAccountsIsKeptApartAndPublishedAsTheWholeMap() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        var events = r.hub.subscribe().makeAsyncIterator()
        await r.cache.recordUsage(five, nil, account: "default", at: Self.t0)
        await r.cache.recordUsage(nil, seven, account: "work", at: Self.t1)
        let first = AccountUsage(fiveHour: five, updatedAt: Self.t0)
        let second = AccountUsage(sevenDay: seven, updatedAt: Self.t1)
        #expect(await events.next()?.event == .usageUpdated(["default": first]))
        #expect(await events.next()?.event == .usageUpdated(["default": first, "work": second]))
    }

    @Test func aPartialEventKeepsTheOtherWindow() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        await r.cache.recordUsage(five, seven, account: "work", at: Self.t0)
        let newer = UsageWindow(utilization: 0.75)
        await r.cache.recordUsage(newer, nil, account: "work", at: Self.t1)
        #expect(await r.state.snapshot.usage["work"] == AccountUsage(fiveHour: newer, sevenDay: seven, updatedAt: Self.t1))
        // An event with neither window changes nothing.
        await r.cache.recordUsage(nil, nil, account: "work", at: Self.t0)
        #expect(await r.state.snapshot.usage["work"]?.updatedAt == Self.t1)
    }

    @Test func removingAnAccountDropsItsUsageEverywhereAndPublishes() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        await r.cache.recordUsage(five, nil, account: "work", at: Self.t0)
        await r.cache.recordUsage(seven, nil, account: "other", at: Self.t0)
        var events = r.hub.subscribe().makeAsyncIterator()
        await r.cache.removeUsage(account: "work")
        guard case let .usageUpdated(map)? = await events.next()?.event else { Issue.record("no usage event"); return }
        #expect(Array(map.keys) == ["other"])

        let (state, cache, _) = restarted(r)
        await cache.load()
        #expect(await state.snapshot.usage.keys.sorted() == ["other"])

        // Removing an account with no usage publishes nothing.
        let before = r.hub.lastSeq
        await r.cache.removeUsage(account: "ghost")
        #expect(r.hub.lastSeq == before)
    }

    @Test func anUnchangedOrEmptyCatalogPublishesNothing() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        await r.cache.recordCatalog(models(2), provider: .claude)
        let seq = r.hub.lastSeq
        await r.cache.recordCatalog(models(2), provider: .claude)
        await r.cache.recordCatalog([], provider: .claude)
        #expect(r.hub.lastSeq == seq)
        await r.cache.recordCatalog(models(3), provider: .claude)
        #expect(r.hub.lastSeq == seq + 1)
    }

    // MARK: Slash commands (#197)

    @Test func slashCommandsPersistPublishOnceAndRestoreWithoutAnEvent() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        var events = r.hub.subscribe().makeAsyncIterator()
        await r.cache.recordSlashCommands(["compact"], provider: .claude)
        #expect(await events.next()?.event == .slashCommandsUpdated(provider: .claude, names: ["compact"]))
        #expect(await r.cache.hasSlashCommands(provider: .claude))
        let seq = r.hub.lastSeq
        await r.cache.recordSlashCommands(["compact"], provider: .claude)
        await r.cache.recordSlashCommands(["/compact"], provider: .claude)
        #expect(r.hub.lastSeq == seq)
        #expect(await r.state.snapshot.claudeSlashCommands == ["compact"])

        let (state, cache, hub) = restarted(r)
        await cache.load()
        #expect(await state.snapshot.claudeSlashCommands == ["compact"])
        #expect(await cache.hasSlashCommands(provider: .claude))
        #expect(hub.lastSeq == 0)
    }

    @Test func anEmptySlashCommandRecordChangesNothing() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        await r.cache.recordSlashCommands([], provider: .claude)
        #expect(!(await r.cache.hasSlashCommands(provider: .claude)))
        #expect(r.hub.lastSeq == 0)
        #expect(!FileManager.default.fileExists(atPath: r.file.path))
        await r.cache.recordSlashCommands(["compact"], provider: .claude)
        let seq = r.hub.lastSeq
        await r.cache.recordSlashCommands([], provider: .claude)
        await r.cache.recordSlashCommands(["", "/"], provider: .claude)
        #expect(r.hub.lastSeq == seq)
        #expect(await r.state.snapshot.claudeSlashCommands == ["compact"])
    }

    @Test func aFileWrittenBeforeSlashCommandsLoadsWithNoneAndKeepsUsageAndCatalog() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        try Data(#"{"version":1,"usage":{},"modelCatalog":[{"value":"m","displayName":"M"}]}"#.utf8).write(to: r.file)
        let issues = await r.cache.load()
        #expect(issues.isEmpty)
        #expect(!(await r.cache.hasSlashCommands(provider: .claude)))
        #expect(await r.state.snapshot.claudeSlashCommands.isEmpty)
        #expect(await r.cache.hasCatalog(provider: .claude))
    }

    @Test func aWrongTypedSlashCommandsFieldLosesOnlyTheCommands() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        try Data(#"{"version":1,"usage":{},"modelCatalog":[{"value":"m","displayName":"M"}],"slashCommands":"x"}"#.utf8).write(to: r.file)
        let issues = await r.cache.load()
        #expect(issues.isEmpty)
        #expect(!(await r.cache.hasSlashCommands(provider: .claude)))
        #expect(await r.state.snapshot.claudeModelCatalog.map(\.value) == ["m"])
    }

    @Test func aHostileSlashCommandListLoadsSanitized() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let names = ["/compact", "compact", "bad\nname"] + (0..<600).map { "c\($0)" }
        let list = try String(decoding: JSONEncoder().encode(names), as: UTF8.self)
        try Data(#"{"version":1,"usage":{},"modelCatalog":[],"slashCommands":\#(list)}"#.utf8).write(to: r.file)
        await r.cache.load()
        let loaded = await r.state.snapshot.claudeSlashCommands
        #expect(loaded.count == SlashCommandList.maxCount)
        #expect(loaded.first == "compact" && loaded[1] == "c0")
        #expect(Set(loaded).count == loaded.count)
        #expect(!loaded.contains { $0.hasPrefix("/") || $0.contains("\n") })
    }

    @Test func usageForAnUnknownAccountIsIgnoredButDefaultIsAlwaysAllowed() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let cache = HostCacheStore(url: r.file, state: r.state, isKnownAccount: { $0 == "work" })
        await cache.load()
        await cache.recordUsage(five, nil, account: "gone", at: Self.t0)
        #expect(await r.state.snapshot.usage.isEmpty)
        await cache.recordUsage(five, nil, account: "work", at: Self.t0)
        await cache.recordUsage(five, nil, account: Account.defaultID, at: Self.t0)
        #expect(await r.state.snapshot.usage.keys.sorted() == ["default", "work"])
    }

    /// Codex's System account keeps its usage and plan under `default:codex`, apart from Claude's `default`; both are
    /// always allowed, though the account store knows neither.
    @Test func theClaudeAndCodexSystemAccountsAreKeptApartAndPersist() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let cache = HostCacheStore(url: r.file, state: r.state, isKnownAccount: { _ in false })
        await cache.load()
        let codex = Account.systemID(for: .codex)
        await cache.recordUsage(five, nil, account: Account.defaultID, at: Self.t0)
        await cache.recordPlan("max", account: Account.defaultID, at: Self.t0)
        await cache.recordUsage(nil, seven, account: codex, at: Self.t1)
        await cache.recordPlan("plus", account: codex, at: Self.t1)
        // A plan cleared on one leaves the other.
        await cache.recordPlan(nil, account: Account.defaultID, at: Self.t1)
        let claude = AccountUsage(fiveHour: five, updatedAt: Self.t0)
        let codexUsage = AccountUsage(sevenDay: seven, updatedAt: Self.t1, plan: "plus")
        #expect(await r.state.snapshot.usage == [Account.defaultID: claude, codex: codexUsage])

        let (state, reloaded, _) = restarted(r)
        await reloaded.load()
        #expect(await state.snapshot.usage == [Account.defaultID: claude, codex: codexUsage])
        // Removing one leaves the other.
        await reloaded.removeUsage(account: codex)
        #expect(await state.snapshot.usage == [Account.defaultID: claude])
    }

    @Test func anOldFileWithoutTheCodexKeyLoadsWithClaudesDefaultOnly() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        try Data(#"""
        {"version":1,"usage":{"default":{"fiveHour":{"utilization":0.25},"plan":"max","updatedAt":"2026-10-01T00:00:00Z"},"work":{"sevenDay":{"utilization":0.5},"updatedAt":"2026-10-01T00:00:00Z"}},"modelCatalog":[]}
        """#.utf8).write(to: r.file)
        let issues = await r.cache.load()
        #expect(issues.isEmpty)
        let usage = await r.state.snapshot.usage
        #expect(usage.keys.sorted() == ["default", "work"])
        #expect(usage["default"]?.plan == "max")
        #expect(usage[Account.systemID(for: .codex)] == nil)
        // The first Codex record adds its key beside them.
        await r.cache.recordPlan("plus", account: Account.systemID(for: .codex), at: Self.t1)
        #expect(await r.state.snapshot.usage.keys.sorted() == ["default", "default:codex", "work"])
        #expect(await r.state.snapshot.usage["default"]?.plan == "max")
    }

    @Test func theRecordTimeAccountCapRefusesNewAccountsButUpdatesKnownOnes() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        for index in 0..<HostCacheStore.maxAccounts { await r.cache.recordUsage(five, nil, account: "a\(index)", at: Self.t0) }
        await r.cache.recordUsage(five, nil, account: "extra", at: Self.t0)
        var snapshot = await r.state.snapshot
        #expect(snapshot.usage.count == HostCacheStore.maxAccounts && snapshot.usage["extra"] == nil)
        await r.cache.recordUsage(seven, nil, account: "a0", at: Self.t1)
        snapshot = await r.state.snapshot
        #expect(snapshot.usage["a0"]?.fiveHour == seven)
    }

    @Test func aFailingWriteKeepsMemoryAndPublishesWithoutCrashing() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        // The cache file's parent is a regular file, so neither the directory nor the file can be made.
        let blocker = r.temp.url.appending(path: "blocker")
        try Data("x".utf8).write(to: blocker)
        let cache = HostCacheStore(url: blocker.appending(path: "claude-cache.json"), state: r.state)
        await cache.load()
        var events = r.hub.subscribe().makeAsyncIterator()
        await cache.recordUsage(five, nil, account: "work", at: Self.t0)
        await cache.recordCatalog(models(1), provider: .claude)
        #expect(await events.next()?.event == .usageUpdated(["work": AccountUsage(fiveHour: five, updatedAt: Self.t0)]))
        #expect(await events.next()?.event == .modelCatalogUpdated(provider: .claude, models: models(1)))
        #expect(await r.state.snapshot.claudeModelCatalog == models(1))
    }

    @Test func anUnchangedReportIsSkippedWhileFreshAndTakenOnceStale() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        await r.cache.recordUsage(five, seven, account: "work", at: Self.t0)
        let seq = r.hub.lastSeq
        await r.cache.recordUsage(five, nil, account: "work", at: Self.t0.addingTimeInterval(30))
        #expect(r.hub.lastSeq == seq)
        #expect(await r.state.snapshot.usage["work"]?.updatedAt == Self.t0)
        await r.cache.recordUsage(five, nil, account: "work", at: Self.t0.addingTimeInterval(61))
        #expect(r.hub.lastSeq == seq + 1)
        #expect(await r.state.snapshot.usage["work"]?.updatedAt == Self.t0.addingTimeInterval(61))
        // A changed window is never skipped.
        await r.cache.recordUsage(seven, nil, account: "work", at: Self.t0.addingTimeInterval(62))
        #expect(r.hub.lastSeq == seq + 2)
    }

    @Test func hostileUtilizationIsClampedOrDroppedOnLoadAndRecord() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let hostile = ["high": AccountUsage(fiveHour: UsageWindow(utilization: 5), sevenDay: UsageWindow(utilization: -2), updatedAt: Self.t0)]
        try PercolatorJSON.encoder().encode(File(version: 1, usage: hostile, modelCatalog: [])).write(to: r.file)
        await r.cache.load()
        let high = try #require(await r.state.snapshot.usage["high"])
        #expect(high.fiveHour?.utilization == 1 && high.sevenDay?.utilization == 0)

        await r.cache.recordUsage(UsageWindow(utilization: 9), UsageWindow(utilization: .nan), account: "rec", at: Self.t0)
        let rec = try #require(await r.state.snapshot.usage["rec"])
        #expect(rec.fiveHour?.utilization == 1 && rec.sevenDay == nil)
    }

    /// Over-long catalog strings: a value (or resolved model) is dropped, the names cut at a character boundary.
    func hostileCatalog() -> [ModelInfo] {
        [
            ModelInfo(value: String(repeating: "v", count: 129), displayName: "Too long"),
            ModelInfo(
                value: "opus", resolvedModel: String(repeating: "r", count: 129), displayName: String(repeating: "é", count: 100),
                description: String(repeating: "d", count: 300), effortLevels: ["low", String(repeating: "x", count: 17), "high"]),
            ModelInfo(value: String(repeating: "a", count: 128), displayName: "Exact"),
        ]
    }

    func expectSanitizedCatalog(_ catalog: [ModelInfo]) {
        #expect(catalog.map(\.value) == ["opus", String(repeating: "a", count: 128)])
        guard let opus = catalog.first else { return }
        #expect(opus.resolvedModel == nil)
        // "é" is 2 bytes: 64 of them fill 128 bytes.
        #expect(opus.displayName == String(repeating: "é", count: 64))
        #expect(opus.description == String(repeating: "d", count: 256))
        #expect(opus.effortLevels == ["low", "high"])
    }

    @Test func overLongCatalogStringsAreDroppedOrTrimmedOnLoadAndOnRecord() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        try PercolatorJSON.encoder().encode(File(version: 1, usage: [:], modelCatalog: hostileCatalog())).write(to: r.file)
        await r.cache.load()
        expectSanitizedCatalog(await r.state.snapshot.claudeModelCatalog)

        let (state, cache, _) = restarted(r)
        try FileManager.default.removeItem(at: r.file)
        await cache.load()
        await cache.recordCatalog(hostileCatalog(), provider: .claude)
        expectSanitizedCatalog(await state.snapshot.claudeModelCatalog)
        // A displayName cut at an odd byte count never splits a character.
        let odd = String(repeating: "a", count: 127) + "é"
        await cache.recordCatalog([ModelInfo(value: "m", displayName: odd)], provider: .claude)
        #expect(await state.snapshot.claudeModelCatalog.first?.displayName == String(repeating: "a", count: 127))
    }

    // MARK: Per provider (#220)

    static let codex: ProviderID = "codex"

    /// The cache file as parsed JSON.
    func fileObject(_ r: Rig) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: r.file)) as? [String: Any])
    }

    @Test func aFileFromBeforeProvidersLoadsAsClaudesAndKeepsUsage() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let old = #"{"version":1,"usage":{"work":{"fiveHour":{"utilization":0.5},"updatedAt":"2026-10-01T00:00:00Z"}},"#
            + #""modelCatalog":[{"value":"m","displayName":"M"}],"slashCommands":["compact"]}"#
        try Data(old.utf8).write(to: r.file)
        #expect(await r.cache.load().isEmpty)
        let snapshot = await r.state.snapshot
        #expect(snapshot.modelCatalogs == [.claude: [ModelInfo(value: "m", displayName: "M")]])
        #expect(snapshot.slashCommands == [.claude: ["compact"]])
        #expect(snapshot.usage["work"]?.fiveHour?.utilization == 0.5)
        #expect(await r.cache.hasCatalog(provider: .claude))
        #expect(!(await r.cache.hasCatalog(provider: Self.codex)))
        #expect(await r.cache.hasSlashCommands(provider: .claude))
        #expect(!(await r.cache.hasSlashCommands(provider: Self.codex)))
    }

    @Test func writesUseThePerProviderKeysOnly() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        try Data(#"{"version":1,"usage":{},"modelCatalog":[{"value":"m","displayName":"M"}],"slashCommands":["compact"]}"#.utf8).write(to: r.file)
        await r.cache.load()
        await r.cache.recordCatalog(models(1), provider: Self.codex)
        let object = try fileObject(r)
        #expect(object["version"] as? Int == 1)
        #expect(object["modelCatalog"] == nil && object["slashCommands"] == nil)
        let catalogs = try #require(object["modelCatalogs"] as? [String: Any])
        #expect(Set(catalogs.keys) == ["claude", "codex"])
        let commands = try #require(object["providerSlashCommands"] as? [String: [String]])
        #expect(commands == ["claude": ["compact"]])

        let (state, cache, _) = restarted(r)
        #expect(await cache.load().isEmpty)
        #expect(await state.snapshot.modelCatalogs == [.claude: [ModelInfo(value: "m", displayName: "M")], Self.codex: models(1)])
        #expect(await state.snapshot.slashCommands == [.claude: ["compact"]])
    }

    @Test func providersAreKeptApartAndEachPublishesOncePerChange() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        var events = r.hub.subscribe().makeAsyncIterator()
        await r.cache.recordCatalog(models(2), provider: .claude)
        await r.cache.recordCatalog(models(2), provider: .claude)
        await r.cache.recordCatalog(models(1), provider: Self.codex)
        await r.cache.recordCatalog(models(1), provider: Self.codex)
        await r.cache.recordCatalog([], provider: Self.codex)
        await r.cache.recordSlashCommands(["compact"], provider: .claude)
        await r.cache.recordSlashCommands(["review"], provider: Self.codex)
        await r.cache.recordSlashCommands(["review"], provider: Self.codex)
        r.hub.publish(.providersUpdated([]))
        #expect(await events.next()?.event == .modelCatalogUpdated(provider: .claude, models: models(2)))
        #expect(await events.next()?.event == .modelCatalogUpdated(provider: Self.codex, models: models(1)))
        #expect(await events.next()?.event == .slashCommandsUpdated(provider: .claude, names: ["compact"]))
        #expect(await events.next()?.event == .slashCommandsUpdated(provider: Self.codex, names: ["review"]))
        #expect(await events.next()?.event == .providersUpdated([]))
        // One provider's record leaves the other's alone.
        await r.cache.recordCatalog(models(3), provider: Self.codex)
        let snapshot = await r.state.snapshot
        #expect(snapshot.modelCatalogs == [.claude: models(2), Self.codex: models(3)])
        #expect(snapshot.slashCommands == [.claude: ["compact"], Self.codex: ["review"]])
    }

    @Test func theWelcomeCarriesEveryProvidersCatalogAndCommandsAfterARestart() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        await r.cache.recordCatalog(models(2), provider: .claude)
        await r.cache.recordCatalog(models(1), provider: Self.codex)
        await r.cache.recordSlashCommands(["review"], provider: Self.codex)
        let (state, cache, hub) = restarted(r)
        await cache.load()
        let welcome = await state.welcomeState().snapshot
        #expect(welcome.modelCatalogs == [.claude: models(2), Self.codex: models(1)])
        #expect(welcome.slashCommands == [Self.codex: ["review"]])
        // Restored without events.
        #expect(hub.lastSeq == 0)
    }

    @Test func anUnknownProvidersEntriesLoadAndSurviveAWrite() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let file = #"{"version":1,"usage":{},"modelCatalogs":{"from-the-future":[{"value":"f","displayName":"F"}]},"#
            + #""providerSlashCommands":{"from-the-future":["warp"]}}"#
        try Data(file.utf8).write(to: r.file)
        #expect(await r.cache.load().isEmpty)
        #expect(await r.state.snapshot.modelCatalogs == ["from-the-future": [ModelInfo(value: "f", displayName: "F")]])
        await r.cache.recordCatalog(models(1), provider: .claude)
        let object = try fileObject(r)
        let catalogs = try #require(object["modelCatalogs"] as? [String: Any])
        #expect(Set(catalogs.keys) == ["claude", "from-the-future"])
        #expect(object["providerSlashCommands"] as? [String: [String]] == ["from-the-future": ["warp"]])
    }

    @Test func aWrongTypedProviderEntryCostsOnlyThatEntry() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let long = String(repeating: "p", count: HostCacheStore.maxProviderKeyBytes + 1)
        let file = #"{"version":1,"usage":{"work":{"plan":"Pro","updatedAt":"2026-10-01T00:00:00Z"}},"#
            + #""modelCatalogs":{"claude":"x","codex":[{"value":"c","displayName":"C"}],"":[{"value":"e","displayName":"E"}],"#
            + #""\#(long)":[{"value":"l","displayName":"L"}],"empty":[]},"#
            + #""providerSlashCommands":{"claude":["compact"],"codex":5,"slashes":["/"]}}"#
        try Data(file.utf8).write(to: r.file)
        // The wrong-typed entries are reported (logged as warnings); the rest loads.
        let issues = await r.cache.load()
        #expect(issues.map(\.message) == [
            #"modelCatalogs: dropped provider "claude" (not a list of the right type)"#,
            #"providerSlashCommands: dropped provider "codex" (not a list of the right type)"#,
            "modelCatalogs: dropped provider \"(empty)\" (empty or over-long provider id)",
            "modelCatalogs: dropped provider \"\(long.prefix(16))…\" (empty or over-long provider id)",
            #"providerSlashCommands: dropped provider "slashes" (nothing usable in its list)"#,
        ])
        #expect(issues.allSatisfy { $0.file == r.file.path })
        let snapshot = await r.state.snapshot
        #expect(snapshot.modelCatalogs == [Self.codex: [ModelInfo(value: "c", displayName: "C")]])
        #expect(snapshot.slashCommands == [.claude: ["compact"]])
        #expect(snapshot.usage["work"]?.plan == "Pro")
    }

    @Test func aWrongTypedPerProviderMapCostsOnlyThatMap() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        try Data(#"{"version":1,"usage":{},"modelCatalogs":["x"],"providerSlashCommands":{"claude":["compact"]}}"#.utf8).write(to: r.file)
        let issues = await r.cache.load()
        #expect(issues.map(\.message) == ["modelCatalogs: dropped the whole map (not an object of lists)"])
        #expect(await r.state.snapshot.modelCatalogs.isEmpty)
        #expect(await r.state.snapshot.slashCommands == [.claude: ["compact"]])
    }

    @Test func aListThatSanitizesToNothingIsReported() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let long = String(repeating: "m", count: HostCacheStore.maxValueBytes + 1)
        let file = #"{"version":1,"usage":{},"modelCatalogs":{"claude":[{"value":"\#(long)","displayName":"X"}],"empty":[]},"#
            + #""providerSlashCommands":{"claude":["compact"]}}"#
        try Data(file.utf8).write(to: r.file)
        let issues = await r.cache.load()
        // A stored empty list is not a loss; a non-empty one that sanitizes to nothing is.
        #expect(issues.map(\.message) == [#"modelCatalogs: dropped provider "claude" (nothing usable in its list)"#])
        #expect(await r.state.snapshot.modelCatalogs.isEmpty)
    }

    @Test func theNewKeysWinOverTheLegacyOnes() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let file = #"{"version":1,"usage":{},"modelCatalog":[{"value":"old","displayName":"Old"}],"slashCommands":["old"],"#
            + #""modelCatalogs":{"claude":[{"value":"new","displayName":"New"}]},"providerSlashCommands":{"claude":["new"]}}"#
        try Data(file.utf8).write(to: r.file)
        await r.cache.load()
        #expect(await r.state.snapshot.claudeModelCatalog.map(\.value) == ["new"])
        #expect(await r.state.snapshot.claudeSlashCommands == ["new"])
    }

    @Test func theProviderCountIsCappedOnLoadClaudeFirst() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        var catalogs: [String: [ModelInfo]] = ["claude": models(1)]
        var commands: [String: [String]] = ["claude": ["compact"]]
        for index in 0..<(HostCacheStore.maxProviders + 4) {
            catalogs["p\(index)"] = models(1)
            commands["p\(index)"] = ["c"]
        }
        let object: [String: Any] = [
            "version": 1, "usage": [String: Any](),
            "modelCatalogs": try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(catalogs)),
            "providerSlashCommands": commands,
        ]
        try JSONSerialization.data(withJSONObject: object).write(to: r.file)
        let issues = await r.cache.load()
        // One warning per map, naming the providers it dropped (Claude is kept first, then by id).
        #expect(issues.count == 2)
        #expect(issues.first?.message.hasPrefix("modelCatalogs: dropped 5 provider(s) beyond the cap of \(HostCacheStore.maxProviders)") == true)
        #expect(issues.last?.message.hasPrefix("providerSlashCommands: dropped 5 provider(s)") == true)
        let snapshot = await r.state.snapshot
        #expect(snapshot.modelCatalogs.count == HostCacheStore.maxProviders && snapshot.modelCatalogs[.claude] == models(1))
        #expect(snapshot.slashCommands.count == HostCacheStore.maxProviders && snapshot.slashCommands[.claude] == ["compact"])
    }

    @Test func theProviderCountIsCappedOnRecordButAKnownProviderStillUpdates() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        for index in 0..<HostCacheStore.maxProviders {
            await r.cache.recordCatalog(models(1), provider: ProviderID("p\(index)"))
            await r.cache.recordSlashCommands(["c"], provider: ProviderID("p\(index)"))
        }
        let seq = r.hub.lastSeq
        await r.cache.recordCatalog(models(1), provider: "extra")
        await r.cache.recordSlashCommands(["c"], provider: "extra")
        #expect(r.hub.lastSeq == seq)
        #expect(!(await r.cache.hasCatalog(provider: "extra")))
        #expect(!(await r.cache.hasSlashCommands(provider: "extra")))
        await r.cache.recordCatalog(models(2), provider: "p0")
        await r.cache.recordSlashCommands(["d"], provider: "p0")
        #expect(await r.state.snapshot.modelCatalogs["p0"] == models(2))
        #expect(await r.state.snapshot.slashCommands["p0"] == ["d"])
    }

    @Test func aNewerFileIsNeverOverwrittenByAnyProvidersRecord() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let newer = Data(#"{"version": 2, "usage": {}, "modelCatalogs": {}}"#.utf8)
        try newer.write(to: r.file)
        #expect(await r.cache.load().count == 1)
        await r.cache.recordCatalog(models(1), provider: Self.codex)
        await r.cache.recordSlashCommands(["review"], provider: Self.codex)
        #expect(try Data(contentsOf: r.file) == newer)
        #expect(await r.state.snapshot.modelCatalogs == [Self.codex: models(1)])
    }

    @Test func aCorruptFileStartsWithNoProvidersCatalogs() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        try Data(#"{"version":1,"modelCatalogs":{"claude":[]}"#.utf8).write(to: r.file)
        #expect(await r.cache.load().count == 1)
        let snapshot = await r.state.snapshot
        #expect(snapshot.modelCatalogs.isEmpty && snapshot.slashCommands.isEmpty)
    }

    @Test func windowDurationsAreKeptWhenSaneAndDroppedOtherwise() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let window = { (minutes: Int) in UsageWindow(utilization: 0.5, durationMinutes: minutes) }
        let usage = [
            "fine": AccountUsage(fiveHour: window(300), sevenDay: window(10_080), updatedAt: Self.t0),
            "bad": AccountUsage(fiveHour: window(-5), sevenDay: window(HostCacheStore.maxDurationMinutes + 1), updatedAt: Self.t0),
            "zero": AccountUsage(fiveHour: window(0), updatedAt: Self.t0),
        ]
        try PercolatorJSON.encoder().encode(File(version: 1, usage: usage, modelCatalog: [])).write(to: r.file)
        await r.cache.load()
        var snapshot = await r.state.snapshot
        #expect(snapshot.usage["fine"]?.fiveHour?.durationMinutes == 300 && snapshot.usage["fine"]?.sevenDay?.durationMinutes == 10_080)
        #expect(snapshot.usage["bad"]?.fiveHour?.durationMinutes == nil && snapshot.usage["bad"]?.sevenDay?.durationMinutes == nil)
        #expect(snapshot.usage["bad"]?.fiveHour?.utilization == 0.5)
        #expect(snapshot.usage["zero"]?.fiveHour?.durationMinutes == nil)

        await r.cache.recordUsage(window(-1), window(10_080), account: "rec", at: Self.t0)
        snapshot = await r.state.snapshot
        #expect(snapshot.usage["rec"]?.fiveHour?.durationMinutes == nil && snapshot.usage["rec"]?.sevenDay?.durationMinutes == 10_080)
        let (state, cache, _) = restarted(r)
        await cache.load()
        #expect(await state.snapshot.usage["rec"]?.sevenDay?.durationMinutes == 10_080)
    }

    @Test(.timeLimit(.minutes(1)))
    func aLaunchsCatalogGoesUnderTheAgentsProvider() async throws {
        let cache = RecordingHostCache()
        let f = try await ManagerFixture.make(hostCache: cache)
        defer { f.temp.remove() }
        let claude = try await f.rootSession(named: "claude")
        let other = try await f.manager.createSession(SessionCreateParams(projectID: claude.projectID, name: "other", workspace: .root)).session
        _ = try await f.store.updateSession(other.id) { $0.agents[0].provider = Self.codex }
        await f.agents.recordForTesting(.catalog(models(1)), agent: claude.agents[0].id, session: claude.id)
        await f.agents.recordForTesting(.catalog(models(2)), agent: other.agents[0].id, session: other.id)
        let records = await cache.catalogRecords
        #expect(records.map(\.provider) == [.claude, Self.codex])
        #expect(records.map(\.models) == [models(1), models(2)])
    }

    // MARK: Plan

    @Test func aPlanIsPersistedReloadedAndPublished() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        var events = r.hub.subscribe().makeAsyncIterator()
        await r.cache.recordPlan("Claude Pro", account: Account.defaultID, at: Self.t0)
        let planOnly = AccountUsage(updatedAt: Self.t0, plan: "Claude Pro")
        #expect(await events.next()?.event == .usageUpdated(["default": planOnly]))

        let (state, cache, _) = restarted(r)
        #expect(await cache.load().isEmpty)
        #expect(await state.snapshot.usage == ["default": planOnly])
    }

    @Test func aPlanOnlyEntryHasNoWindowsAndUsageKeepsThePlan() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        await r.cache.recordPlan("Claude Max", account: "work", at: Self.t0)
        let entry = try #require(await r.state.snapshot.usage["work"])
        #expect(entry.fiveHour == nil && entry.sevenDay == nil && entry.updatedAt == Self.t0)
        await r.cache.recordUsage(five, nil, account: "work", at: Self.t1)
        #expect(await r.state.snapshot.usage["work"] == AccountUsage(fiveHour: five, updatedAt: Self.t1, plan: "Claude Max"))
        // An entry with windows keeps the time its usage was recorded when the plan changes.
        await r.cache.recordPlan("Claude Pro", account: "work", at: Self.t1.addingTimeInterval(500))
        #expect(await r.state.snapshot.usage["work"] == AccountUsage(fiveHour: five, updatedAt: Self.t1, plan: "Claude Pro"))
    }

    @Test func anEqualPlanChangesNothing() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        await r.cache.recordPlan("Claude Pro", account: "work", at: Self.t0)
        let seq = r.hub.lastSeq
        await r.cache.recordPlan("Claude Pro", account: "work", at: Self.t1)
        #expect(r.hub.lastSeq == seq)
        #expect(await r.state.snapshot.usage["work"]?.updatedAt == Self.t0)
    }

    @Test func aPlanForAnUnknownAccountIsIgnoredButDefaultIsAlwaysAllowed() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let cache = HostCacheStore(url: r.file, state: r.state, isKnownAccount: { $0 == "work" })
        await cache.load()
        await cache.recordPlan("Claude Pro", account: "gone", at: Self.t0)
        #expect(await r.state.snapshot.usage.isEmpty)
        await cache.recordPlan("Claude Pro", account: "work", at: Self.t0)
        await cache.recordPlan("Claude Max", account: Account.defaultID, at: Self.t0)
        #expect(await r.state.snapshot.usage.keys.sorted() == ["default", "work"])
    }

    @Test func thePlanRespectsTheAccountCap() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        for index in 0..<HostCacheStore.maxAccounts { await r.cache.recordPlan("Claude Pro", account: "a\(index)", at: Self.t0) }
        await r.cache.recordPlan("Claude Pro", account: "extra", at: Self.t0)
        #expect(await r.state.snapshot.usage.count == HostCacheStore.maxAccounts)
        #expect(await r.state.snapshot.usage["extra"] == nil)
        await r.cache.recordPlan("Claude Max", account: "a0", at: Self.t1)
        #expect(await r.state.snapshot.usage["a0"]?.plan == "Claude Max")
    }

    @Test func aHostilePlanIsDroppedOnLoadAndOnRecord() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let long = String(repeating: "p", count: AccountUsage.maxPlanLength + 1)
        let hostile = [
            "long": AccountUsage(fiveHour: five, updatedAt: Self.t0, plan: long),
            "fine": AccountUsage(updatedAt: Self.t0, plan: String(repeating: "p", count: AccountUsage.maxPlanLength)),
        ]
        try PercolatorJSON.encoder().encode(File(version: 1, usage: hostile, modelCatalog: [])).write(to: r.file)
        await r.cache.load()
        let snapshot = await r.state.snapshot
        #expect(snapshot.usage["long"]?.plan == nil)
        #expect(snapshot.usage["long"]?.fiveHour == five)
        #expect(snapshot.usage["fine"]?.plan == String(repeating: "p", count: AccountUsage.maxPlanLength))

        let seq = r.hub.lastSeq
        await r.cache.recordPlan(long, account: "rec", at: Self.t0)
        await r.cache.recordPlan("   ", account: "rec", at: Self.t0)
        #expect(r.hub.lastSeq == seq)
        #expect(await r.state.snapshot.usage["rec"] == nil)
    }

    @Test func aNilPlanClearsTheStoredOneAndDropsAnEmptiedEntry() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        await r.cache.recordPlan("Claude Pro", account: Account.defaultID, at: Self.t0)
        await r.cache.recordUsage(five, nil, account: "work", at: Self.t0)
        await r.cache.recordPlan("Claude Max", account: "work", at: Self.t0)
        var events = r.hub.subscribe().makeAsyncIterator()

        await r.cache.recordPlan(nil, account: Account.defaultID, at: Self.t1)
        #expect(await events.next()?.event == .usageUpdated(["work": AccountUsage(fiveHour: five, updatedAt: Self.t0, plan: "Claude Max")]))
        await r.cache.recordPlan(nil, account: "work", at: Self.t1)
        #expect(await events.next()?.event == .usageUpdated(["work": AccountUsage(fiveHour: five, updatedAt: Self.t0)]))
        // Nothing to clear: no event.
        let seq = r.hub.lastSeq
        await r.cache.recordPlan(nil, account: "work", at: Self.t1)
        await r.cache.recordPlan(nil, account: "nobody", at: Self.t1)
        #expect(r.hub.lastSeq == seq)

        let (state, cache, _) = restarted(r)
        await cache.load()
        #expect(await state.snapshot.usage == ["work": AccountUsage(fiveHour: five, updatedAt: Self.t0)])
    }

    @Test func aPlanIsStrippedOfControlAndBidiCharactersOnLoadAndOnRecord() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let hostile = ["work": AccountUsage(updatedAt: Self.t0, plan: "\u{202E}Claude\u{0007} Pro")]
        try PercolatorJSON.encoder().encode(File(version: 1, usage: hostile, modelCatalog: [])).write(to: r.file)
        await r.cache.load()
        #expect(await r.state.snapshot.usage["work"]?.plan == "Claude Pro")
        await r.cache.recordPlan("\u{2066}Claude Max\u{2069}", account: "home", at: Self.t0)
        #expect(await r.state.snapshot.usage["home"]?.plan == "Claude Max")
    }

    @Test func accountServiceRemovalDropsTheAccountsUsage() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let cache = HostCacheStore(url: f.paths.claudeCacheFile, state: f.store)
        await cache.load()
        let service = AccountService(
            store: f.accounts, state: f.store, sessions: f.manager,
            logins: AccountLoginService(
                store: f.accounts, binary: { nil }, environment: { [:] }, registry: f.registry, scratchDirectory: LoginFixture.scratch(in: f.temp)
            ),
            binary: { nil }, hostCache: cache
        )
        let account = try await service.create(label: "Work")
        await cache.recordUsage(five, nil, account: account.id, at: Self.t0)
        #expect(await f.store.snapshot.usage[account.id] != nil)
        try await service.remove(account.id, force: false)
        #expect(await f.store.snapshot.usage[account.id] == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func theSupervisorRecordsARateLimitEventUnderThePinnedAccountAndDefault() async throws {
        let late = LateHostCache()
        let f = try await ManagerFixture.make(hostCache: late)
        defer { f.temp.remove() }
        await late.set(HostCacheStore(url: f.paths.claudeCacheFile, state: f.store))
        let pinned = try await f.rootSession(named: "pinned")
        let loose = try await f.manager.createSession(SessionCreateParams(projectID: pinned.projectID, name: "loose", workspace: .root)).session
        let work = try await f.accounts.create(label: "Work")
        #expect(work.id == "work")
        try await f.store.updateSession(pinned.id) { $0.accountID = "work" }

        for session in [pinned, loose] {
            try f.fake.enqueue([
                "#await", FakeLine.initialize(),
                FakeLine.rateLimit(status: "allowed", type: "five_hour", resetsAt: 1_792_191_600, fiveHour: (0.25, 1_792_191_600), sevenDay: nil),
                FakeLine.result(contextWindow: 200_000),
            ])
            try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "hi"))
            let expected = session.id == pinned.id ? "work" : Account.defaultID
            #expect(await TerminalProbe.eventually { await f.store.snapshot.usage[expected]?.fiveHour?.utilization == 0.25 })
        }
        #expect(await f.store.snapshot.usage["work"]?.updatedAt == ManagerFixture.now)
    }
}

private struct File: Codable {
    var version: Int
    var usage: [AccountID: AccountUsage]
    var modelCatalog: [ModelInfo]
    var contextWindows: [String: Int]?

    init(version: Int, usage: [AccountID: AccountUsage], modelCatalog: [ModelInfo], contextWindows: [String: Int]? = nil) {
        self.version = version
        self.usage = usage
        self.modelCatalog = modelCatalog
        self.contextWindows = contextWindows
    }
}
