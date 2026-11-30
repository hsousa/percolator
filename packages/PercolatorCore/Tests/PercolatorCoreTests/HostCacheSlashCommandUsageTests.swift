import Foundation
import PercolatorProtocol
import PercolatorStore
import Testing
@testable import PercolatorCore

/// #824: the host cache counts slash command runs per provider and name (a decayed count, `SlashCommandUse`), persists
/// them in the daemon database, mirrors them into snapshots and publishes `slashCommandUsage`; `slashCommands.used` records one.
@Suite(.timeLimit(.minutes(1))) struct HostCacheSlashCommandUsageTests {
    static let t0 = Date(timeIntervalSince1970: 1_792_000_000)

    struct Rig {
        let temp: TempDir
        let paths: PercolatorPaths
        let hub: EventHub
        let state: StateStore
        let database: DaemonDatabase
        let cache: HostCacheStore

        /// A second daemon life over the same home.
        func restarted() -> (StateStore, HostCacheStore, EventHub) {
            let hub = EventHub()
            let state = StateStore(paths: paths, hub: hub)
            return (state, HostCacheStore(database: database, state: state), hub)
        }
    }

    func rig() throws -> Rig {
        let temp = try TempDir()
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()
        let hub = EventHub()
        let state = StateStore(paths: paths, hub: hub)
        let database = try testDatabase(in: paths.root)
        return Rig(
            temp: temp, paths: paths, hub: hub, state: state, database: database, cache: HostCacheStore(database: database, state: state)
        )
    }

    private func seed(_ r: Rig, _ kind: HostCacheStore.Kind, _ provider: String, _ json: String) throws {
        try seedRow(r.database, .hostCache, owner: kind.rawValue, id: provider, json)
    }

    @Test func aRunPersistsPublishesTheWholeMapAndRestoresWithoutAnEvent() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        var events = r.hub.subscribe().makeAsyncIterator()
        await r.cache.recordSlashCommandUse("ptr:issue", provider: .claude, at: Self.t0)
        let first = SlashCommandUse(score: 1, at: Self.t0)
        #expect(await events.next()?.event == .slashCommandUsageUpdated(provider: .claude, usage: ["ptr:issue": first]))
        let later = Self.t0.addingTimeInterval(SlashCommandUse.halfLife)
        await r.cache.recordSlashCommandUse("ptr:done", provider: .claude, at: later)
        let second = SlashCommandUse(score: 1, at: later)
        #expect(await events.next()?.event == .slashCommandUsageUpdated(provider: .claude, usage: ["ptr:issue": first, "ptr:done": second]))
        await r.cache.recordSlashCommandUse("ptr:issue", provider: .claude, at: later)
        let usage = await r.state.snapshot.slashCommandUsage[.claude]
        #expect(usage?["ptr:issue"] == SlashCommandUse(score: 1.5, at: later))

        let (state, cache, hub) = r.restarted()
        let seq = hub.lastSeq
        await cache.load()
        #expect(await state.snapshot.slashCommandUsage == [.claude: ["ptr:issue": SlashCommandUse(score: 1.5, at: later), "ptr:done": second]])
        #expect(hub.lastSeq == seq, "restoring publishes nothing")
    }

    @Test func providersAreKeptApart() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        await r.cache.recordSlashCommandUse("review", provider: .claude, at: Self.t0)
        await r.cache.recordSlashCommandUse("review", provider: .codex, at: Self.t0)
        await r.cache.recordSlashCommandUse("review", provider: .codex, at: Self.t0)
        let usage = await r.state.snapshot.slashCommandUsage
        #expect(usage[.claude]?["review"]?.score == 1)
        #expect(usage[.codex]?["review"]?.score == 2)
    }

    @Test func unusableNamesAreRefusedAndPublishNothing() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        let seq = r.hub.lastSeq
        for name in ["", "/review", "re\u{202E}view", "a\nb", String(repeating: "x", count: SlashCommandList.maxNameBytes + 1)] {
            await r.cache.recordSlashCommandUse(name, provider: .claude, at: Self.t0)
        }
        await r.cache.recordSlashCommandUse("ok", provider: "", at: Self.t0)
        await r.cache.recordSlashCommandUse("ok", provider: ProviderID(rawValue: String(repeating: "p", count: HostCacheStore.maxProviderKeyBytes + 1)), at: Self.t0)
        #expect(r.hub.lastSeq == seq)
        #expect(await r.state.snapshot.slashCommandUsage.isEmpty)
        #expect(try storedRows(r.database, .hostCache).isEmpty, "nothing written")
    }

    @Test func aProviderBeyondTheCapIsRefused() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.cache.load()
        for index in 0..<HostCacheStore.maxProviders {
            await r.cache.recordSlashCommandUse("a", provider: ProviderID(rawValue: "p\(index)"), at: Self.t0)
        }
        await r.cache.recordSlashCommandUse("a", provider: "extra", at: Self.t0)
        let usage = await r.state.snapshot.slashCommandUsage
        #expect(usage.count == HostCacheStore.maxProviders)
        #expect(usage["extra"] == nil)
        await r.cache.recordSlashCommandUse("b", provider: "p0", at: Self.t0)
        #expect(await r.state.snapshot.slashCommandUsage["p0"]?["b"] != nil, "a stored provider still records")
    }

    @Test func aFullProviderDropsItsLowestScoreForANewCommand() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        // A hand-written row at the cap: c0 the least used.
        let entries = (0..<SlashCommandList.maxCount).map { #""c\#($0)":{"at":"2026-10-14T00:00:00Z","score":\#($0 + 1)}"# }
        try seed(r, .slashUsage, "claude", "{\(entries.joined(separator: ","))}")
        await r.cache.load()
        #expect(await r.state.snapshot.slashCommandUsage[.claude]?.count == SlashCommandList.maxCount)
        await r.cache.recordSlashCommandUse("fresh", provider: .claude, at: Self.t0)
        let usage = try #require(await r.state.snapshot.slashCommandUsage[.claude])
        #expect(usage.count == SlashCommandList.maxCount)
        #expect(usage["fresh"] != nil)
        #expect(usage["c0"] == nil)
        #expect(usage["c1"] != nil)
    }

    @Test func anOverfullRowKeepsTheHighestScores() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let entries = (0...SlashCommandList.maxCount).map { #""c\#($0)":{"at":"2026-10-14T00:00:00Z","score":\#($0 + 1)}"# }
        try seed(r, .slashUsage, "claude", "{\(entries.joined(separator: ","))}")
        await r.cache.load()
        let usage = try #require(await r.state.snapshot.slashCommandUsage[.claude])
        #expect(usage.count == SlashCommandList.maxCount)
        #expect(usage["c0"] == nil)
    }

    @Test func withoutAUsageRowItLoadsEmptyAndKeepsTheRest() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        try seed(r, .slashCommands, "claude", #"["compact"]"#)
        let issues = await r.cache.load()
        #expect(issues.isEmpty)
        #expect(await r.state.snapshot.slashCommandUsage.isEmpty)
        #expect(await r.state.snapshot.slashCommands[.claude] == ["compact"])
        await r.cache.recordSlashCommandUse("compact", provider: .claude, at: Self.t0)
        let (state, cache, _) = r.restarted()
        await cache.load()
        #expect(await state.snapshot.slashCommands[.claude] == ["compact"], "a usage write keeps the commands")
        #expect(await state.snapshot.slashCommandUsage[.claude]?["compact"] == SlashCommandUse(score: 1, at: Self.t0))
    }

    @Test func malformedEntriesDropThemselvesOnly() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let usage = #"{"ok":{"at":"2026-10-14T00:00:00Z","score":2},"neg":{"at":"2026-10-14T00:00:00Z","score":-1},"/slash":{"at":"2026-10-14T00:00:00Z","score":1},"text":"x"}"#
        try seed(r, .slashUsage, "claude", usage)
        try seed(r, .slashUsage, "codex", "[1]")
        try seed(r, .slashUsage, "", #"{"a":{"at":"2026-10-14T00:00:00Z","score":1}}"#)
        try seed(r, .slashCommands, "claude", #"["compact"]"#)
        let issues = await r.cache.load()
        let stored = await r.state.snapshot.slashCommandUsage
        #expect(Array(stored.keys) == [.claude])
        #expect(stored[.claude]?.keys.sorted() == ["ok"])
        #expect(!issues.isEmpty, "dropped entries are named")
        #expect(await r.state.snapshot.slashCommands[.claude] == ["compact"])
    }

    @Test func aWrongTypedUsageRowCostsOnlyItself() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        try seed(r, .slashUsage, "claude", "7")
        try seed(r, .slashCommands, "claude", #"["compact"]"#)
        let issues = await r.cache.load()
        #expect(await r.state.snapshot.slashCommandUsage.isEmpty)
        #expect(await r.state.snapshot.slashCommands[.claude] == ["compact"])
        #expect(issues.contains { $0.message.contains("slashUsage") })
    }

    // MARK: Request

    @Test func theRequestRecordsAtTheSupervisorsNowAndPublishes() async throws {
        let late = LateHostCache()
        let f = try await ManagerFixture.make(hostCache: late)
        defer { f.temp.remove() }
        let cache = HostCacheStore(database: f.database, state: f.store)
        await cache.load()
        await late.set(cache)
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        var events = f.hub.subscribe().makeAsyncIterator()
        #expect(await handler.handle(.slashCommandUsed(SlashCommandUsedParams(provider: .claude, name: "ptr:issue"))) == .accepted)
        #expect(await events.next()?.event
            == .slashCommandUsageUpdated(provider: .claude, usage: ["ptr:issue": SlashCommandUse(score: 1, at: ManagerFixture.now)]))
    }

    @Test func withoutAHostCacheARunIsAcceptedAndKeepsNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        let seq = f.hub.lastSeq
        #expect(await handler.handle(.slashCommandUsed(SlashCommandUsedParams(provider: .claude, name: "review"))) == .accepted)
        #expect(f.hub.lastSeq == seq)
        #expect(await f.store.snapshot.slashCommandUsage.isEmpty)
    }

    @Test func anUnusableNameIsAnInvalidRequest() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        for name in ["", "/x", "a\u{200B}b"] {
            let response = await handler.handle(.slashCommandUsed(SlashCommandUsedParams(provider: .claude, name: name)))
            guard case .failure(let error) = response else { Issue.record("accepted \(name)"); continue }
            #expect(error.code == .invalidRequest)
        }
    }
}
