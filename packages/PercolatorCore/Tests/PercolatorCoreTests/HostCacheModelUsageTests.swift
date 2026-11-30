import Foundation
import PercolatorProtocol
import PercolatorStore
import Testing
@testable import PercolatorCore

/// Per-model weekly windows (`AccountUsage.modelWeekly`, #300) in the host cache.
@Suite(.timeLimit(.minutes(1))) struct HostCacheModelUsageTests {
    static let t0 = Date(timeIntervalSince1970: 1_792_000_000)
    static let t1 = Date(timeIntervalSince1970: 1_792_000_100)
    static let week = 10080

    struct Rig {
        let temp: TempDir
        let paths: PercolatorPaths
        let state: StateStore
        let hub: EventHub
        let database: DaemonDatabase
        let cache: HostCacheStore
    }

    func rig(isKnownAccount: (@Sendable (AccountID) async -> Bool)? = nil) throws -> Rig {
        let temp = try TempDir()
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()
        let hub = EventHub()
        let state = StateStore(paths: paths, hub: hub)
        let database = try testDatabase(in: paths.root)
        let cache = isKnownAccount.map { HostCacheStore(database: database, state: state, isKnownAccount: $0) }
            ?? HostCacheStore(database: database, state: state)
        return Rig(temp: temp, paths: paths, state: state, hub: hub, database: database, cache: cache)
    }

    func restarted(_ r: Rig) -> (StateStore, HostCacheStore) {
        let state = StateStore(paths: r.paths, hub: EventHub())
        return (state, HostCacheStore(database: r.database, state: state))
    }

    static func model(_ name: String, _ utilization: Double = 0.3) -> ModelUsageWindow {
        ModelUsageWindow(name: name, window: UsageWindow(utilization: utilization, resetsAt: t1, durationMinutes: week))
    }

    let five = UsageWindow(utilization: 0.25)

    @Test func aRecordedListPersistsAndRoundTrips() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        let list = [Self.model("Sonnet"), Self.model("Opus", 0.9)]
        await r.cache.recordUsage(five, nil, modelWeekly: list, account: "default", at: Self.t0)
        #expect(await r.state.snapshot.usage["default"]?.modelWeekly == list)
        let (state, cache) = restarted(r)
        #expect(await cache.load().isEmpty)
        #expect(await state.snapshot.usage["default"]
            == AccountUsage(fiveHour: five, updatedAt: Self.t0, modelWeekly: list, modelWeeklyUpdatedAt: Self.t0))
    }

    /// #826: the on-demand refresh reads an entry's age here.
    @Test func usageUpdatedAtIsTheEntrysRecordTime() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        #expect(await r.cache.usageUpdatedAt(account: "default") == nil)
        await r.cache.recordUsage(five, nil, modelWeekly: nil, account: "default", at: Self.t0)
        #expect(await r.cache.usageUpdatedAt(account: "default") == Self.t0)
        #expect(await NoHostCache().usageUpdatedAt(account: "default") == nil, "a cache that keeps nothing knows no age")
    }

    /// #826: a 5-hour/weekly record (live events) keeps an older per-model list: its own time stays, and the entry's
    /// age for the on-demand refresh is the older of the two.
    @Test func theModelListKeepsItsOwnRecordTime() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        await r.cache.recordUsage(five, nil, modelWeekly: [Self.model("Opus")], account: "default", at: Self.t0)
        await r.cache.recordUsage(UsageWindow(utilization: 0.5), nil, modelWeekly: nil, account: "default", at: Self.t1)
        let entry = await r.state.snapshot.usage["default"]
        #expect(entry?.updatedAt == Self.t1)
        #expect(entry?.modelWeeklyUpdatedAt == Self.t0)
        #expect(await r.cache.usageUpdatedAt(account: "default") == Self.t0)
        let (_, cache) = restarted(r)
        await cache.load()
        #expect(await cache.usageUpdatedAt(account: "default") == Self.t0, "persisted")
        await r.cache.recordUsage(nil, nil, modelWeekly: [Self.model("Opus", 0.5)], account: "default", at: Self.t1)
        #expect(await r.cache.usageUpdatedAt(account: "default") == Self.t1)
    }

    @Test func nilKeepsTheStoredListAndEmptyClearsIt() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        let list = [Self.model("Sonnet")]
        await r.cache.recordUsage(five, nil, modelWeekly: list, account: "default", at: Self.t0)
        await r.cache.recordUsage(UsageWindow(utilization: 0.5), nil, modelWeekly: nil, account: "default", at: Self.t1)
        #expect(await r.state.snapshot.usage["default"]?.modelWeekly == list)
        await r.cache.recordUsage(nil, nil, modelWeekly: [], account: "default", at: Self.t1.addingTimeInterval(100))
        #expect(await r.state.snapshot.usage["default"]?.modelWeekly == [])
        #expect(await r.state.snapshot.usage["default"]?.fiveHour?.utilization == 0.5)
    }

    @Test func aChangedListReplacesTheStoredOne() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        await r.cache.recordUsage(nil, nil, modelWeekly: [Self.model("Sonnet"), Self.model("Opus")], account: "default", at: Self.t0)
        await r.cache.recordUsage(nil, nil, modelWeekly: [Self.model("Haiku")], account: "default", at: Self.t1)
        #expect(await r.state.snapshot.usage["default"]?.modelWeekly == [Self.model("Haiku")])
    }

    @Test func anUnchangedEntryWithinTheRefreshIntervalIsNotRepublishedButAChangedListIs() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        let list = [Self.model("Sonnet", 0.3)]
        await r.cache.recordUsage(five, nil, modelWeekly: list, account: "default", at: Self.t0)
        let seq = r.hub.lastSeq
        await r.cache.recordUsage(five, nil, modelWeekly: list, account: "default", at: Self.t0.addingTimeInterval(10))
        #expect(r.hub.lastSeq == seq)
        await r.cache.recordUsage(five, nil, modelWeekly: [Self.model("Sonnet", 0.4)], account: "default", at: Self.t0.addingTimeInterval(20))
        #expect(r.hub.lastSeq > seq)
        #expect(await r.state.snapshot.usage["default"]?.modelWeekly?.first?.window.utilization == 0.4)
    }

    @Test func aListOnlyRecordIsAdmittedAndAnUnknownAccountIsIgnored() async throws {
        let r = try rig(isKnownAccount: { $0 == "work" })
        defer { r.temp.remove() }
        await r.cache.load()
        await r.cache.recordUsage(nil, nil, modelWeekly: [Self.model("Sonnet")], account: "gone", at: Self.t0)
        #expect(await r.state.snapshot.usage.isEmpty)
        await r.cache.recordUsage(nil, nil, modelWeekly: [Self.model("Sonnet")], account: "work", at: Self.t0)
        #expect(await r.state.snapshot.usage["work"]?.modelWeekly == [Self.model("Sonnet")])
        // Neither windows nor a list: nothing to record.
        await r.cache.recordUsage(nil, nil, modelWeekly: nil, account: "default", at: Self.t0)
        #expect(await r.state.snapshot.usage["default"] == nil)
    }

    @Test func recordedListsAreSanitized() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        let long = String(repeating: "n", count: AccountUsage.maxModelNameLength + 1)
        let many = (0..<30).map { Self.model("Extra \($0)") }
        let hostile = [
            Self.model("\u{202E}Sonnet\u{0007} "), Self.model("Sonnet", 0.9), Self.model("  "), Self.model(long),
            Self.model("NaN", .nan), Self.model("Over", 7), ModelUsageWindow(
                name: "BadDuration", window: UsageWindow(utilization: 0.1, durationMinutes: -5)
            ),
        ] + many
        await r.cache.recordUsage(nil, nil, modelWeekly: hostile, account: "default", at: Self.t0)
        let stored = try #require(await r.state.snapshot.usage["default"]?.modelWeekly)
        #expect(stored.count == AccountUsage.maxModelWindows)
        #expect(Array(stored.prefix(3).map(\.name)) == ["Sonnet", "Over", "BadDuration"])
        #expect(stored[0].window.utilization == 0.3, "duplicate name keeps the first")
        #expect(stored[1].window.utilization == 1)
        #expect(stored[2].window.durationMinutes == nil)
    }

    @Test func aRowWithoutTheFieldLoadsWithNil() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        try seedRow(
            r.database, .hostCache, owner: HostCacheStore.Kind.usage.rawValue, id: "default",
            #"{"fiveHour":{"utilization":0.2},"updatedAt":"2026-10-14T17:46:40Z"}"#
        )
        #expect(await r.cache.load().isEmpty)
        let entry = try #require(await r.state.snapshot.usage["default"])
        #expect(entry.fiveHour?.utilization == 0.2 && entry.modelWeekly == nil)
    }

    @Test func aHostileStoredListIsSanitizedOnLoad() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let long = String(repeating: "n", count: 200)
        let extra = (0..<30).map { #"{"name":"X\#($0)","window":{"utilization":0.1}}"# }.joined(separator: ",")
        let json = #"""
        {"updatedAt":"2026-10-14T17:46:40Z","modelWeekly":[
        {"name":"\u202eSonnet\u0007","window":{"utilization":5,"durationMinutes":99999999}},
        {"name":"Sonnet","window":{"utilization":0.2}},
        {"name":"","window":{"utilization":0.2}},
        {"name":"\#(long)","window":{"utilization":0.2}},
        \#(extra)]}
        """#
        try seedRow(r.database, .hostCache, owner: HostCacheStore.Kind.usage.rawValue, id: "default", json)
        _ = await r.cache.load()
        let stored = try #require(await r.state.snapshot.usage["default"]?.modelWeekly)
        #expect(stored.count == AccountUsage.maxModelWindows)
        #expect(stored[0].name == "Sonnet" && stored[0].window.utilization == 1 && stored[0].window.durationMinutes == nil)
        #expect(stored[1].name == "X0")
    }

    @Test func clearingThePlanKeepsAnEntryThatOnlyHasAList() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        await r.cache.recordUsage(nil, nil, modelWeekly: [Self.model("Sonnet")], account: "default", at: Self.t0)
        await r.cache.recordPlan("Claude Pro", account: "default", at: Self.t0)
        await r.cache.recordPlan(nil, account: "default", at: Self.t1)
        #expect(await r.state.snapshot.usage["default"]
            == AccountUsage(updatedAt: Self.t0, modelWeekly: [Self.model("Sonnet")], modelWeeklyUpdatedAt: Self.t0))
        // An empty list counts as nothing: the plan-only rule applies.
        await r.cache.recordUsage(nil, nil, modelWeekly: [], account: "other", at: Self.t0)
        await r.cache.recordPlan("Claude Pro", account: "other", at: Self.t0)
        await r.cache.recordPlan(nil, account: "other", at: Self.t1)
        #expect(await r.state.snapshot.usage["other"] == nil)
    }
}
