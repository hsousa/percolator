import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// #826: a usage popover opening sends `usage.refresh` for its account (a plain request).
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreUsageRefreshTests {
    private func sent(_ link: ScriptedLink) -> [AccountID] {
        link.requests.compactMap { if case .usageRefresh(let target) = $0 { target.accountID } else { nil } }
    }

    private func connected(_ link: ScriptedLink) async -> DaemonStore {
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return store
    }

    @Test func theKeyGoesOut() async throws {
        let link = ScriptedLink(welcome: Fixtures.welcome())
        let store = await connected(link)
        try await store.refreshUsage("default:codex")
        #expect(sent(link) == ["default:codex"])
        await store.stop()
    }

    @Test func aRefusalThrowsItsError() async {
        let link = ScriptedLink(welcome: Fixtures.welcome()) { request in
            if case .usageRefresh = request { return .failure(ProtocolError(code: .invalidRequest, message: "unknown method")) }
            return .accepted
        }
        let store = await connected(link)
        await #expect(throws: ProtocolError.self) { try await store.refreshUsage(Account.defaultID) }
        await store.stop()
    }

    @Test func anotherAnswerIsUnexpected() async {
        let link = ScriptedLink(welcome: Fixtures.welcome()) { request in
            if case .usageRefresh = request { return .accounts([]) }
            return .accepted
        }
        let store = await connected(link)
        await #expect(throws: ClientError.unexpectedResponse) { try await store.refreshUsage(Account.defaultID) }
        await store.stop()
    }

    @Test func withoutALinkItThrows() async {
        let store = DaemonStore(connector: ScriptedConnector(), sleep: SleepGate().sleeper)
        await #expect(throws: ClientError.connectionClosed) { try await store.refreshUsage(Account.defaultID) }
    }
}
