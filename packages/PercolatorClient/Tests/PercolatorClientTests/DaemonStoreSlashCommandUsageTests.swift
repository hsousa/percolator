import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// #824: the store mirrors the host's slash command usage (Welcome, then per-provider events) and reports a run with
/// `slashCommands.used`.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreSlashCommandUsageTests {
    static let codex: ProviderID = "codex"
    static let t0 = Date(timeIntervalSince1970: 1_792_000_000)

    private static func welcome(_ usage: [ProviderID: [String: SlashCommandUse]]) throws -> Welcome {
        let welcome = Welcome(
            protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: Fixtures.host,
            snapshot: Snapshot(projects: [], sessions: [], slashCommandUsage: usage), seq: 0)
        return try JSONDecoder().decode(Welcome.self, from: JSONEncoder().encode(welcome))
    }

    private func connected(_ link: ScriptedLink) async -> DaemonStore {
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return store
    }

    private func sent(_ link: ScriptedLink) -> [SlashCommandUsedParams] {
        link.requests.compactMap { if case .slashCommandUsed(let params) = $0 { params } else { nil } }
    }

    @Test func theWelcomeSeedsUsageAndScoresDecayToNow() async throws {
        let use = SlashCommandUse(score: 4, at: Self.t0)
        let link = ScriptedLink(welcome: try Self.welcome([.claude: ["ptr:issue": use], Self.codex: ["review": use]]))
        let store = await connected(link)
        #expect(store.slashCommandUsageByProvider == [.claude: ["ptr:issue": use], Self.codex: ["review": use]])
        #expect(store.slashCommandUsage(for: nil, at: Self.t0) == ["ptr:issue": 4], "nil is Claude")
        let halfLater = Self.t0.addingTimeInterval(SlashCommandUse.halfLife)
        #expect(store.slashCommandUsage(for: Self.codex, at: halfLater) == ["review": 2])
        #expect(store.slashCommandUsage(for: "gemini", at: Self.t0).isEmpty)
        await store.stop()
    }

    @Test func anEventReplacesOnlyItsProvidersMap() async throws {
        let use = SlashCommandUse(score: 1, at: Self.t0)
        let link = ScriptedLink(welcome: try Self.welcome([.claude: ["a": use], Self.codex: ["b": use]]))
        let store = await connected(link)
        link.emit(1, .slashCommandUsageUpdated(provider: .claude, usage: ["c": use]))
        await waitUntil { store.slashCommandUsageByProvider[.claude] == ["c": use] }
        #expect(store.slashCommandUsageByProvider[Self.codex] == ["b": use])
        link.emit(2, .slashCommandUsageUpdated(provider: Self.codex, usage: [:]))
        await waitUntil { store.slashCommandUsageByProvider[Self.codex] == nil }
        await store.stop()
    }

    @Test func aRunGoesOutUnderItsProvider() async throws {
        let link = ScriptedLink(welcome: try Self.welcome([:]))
        let store = await connected(link)
        try await store.recordSlashCommandUse("ptr:issue", provider: nil)
        try await store.recordSlashCommandUse("review", provider: Self.codex)
        #expect(sent(link) == [
            SlashCommandUsedParams(provider: .claude, name: "ptr:issue"), SlashCommandUsedParams(provider: Self.codex, name: "review"),
        ])
        await store.stop()
    }

    @Test func aRefusalOrAnotherAnswerThrows() async throws {
        let link = ScriptedLink(welcome: try Self.welcome([:])) { request in
            guard case .slashCommandUsed(let params) = request else { return .accepted }
            return params.name == "bad" ? .failure(ProtocolError(code: .invalidRequest, message: "no")) : .accounts([])
        }
        let store = await connected(link)
        await #expect(throws: ProtocolError.self) { try await store.recordSlashCommandUse("bad", provider: nil) }
        await #expect(throws: ClientError.unexpectedResponse) { try await store.recordSlashCommandUse("ok", provider: nil) }
        await store.stop()
    }
}
