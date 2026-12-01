import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// #1127: `client.activity` to one host: sent after every connect and on change, once per change per link.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreActivityTests {
    static let active = ClientActivityParams(state: .active, notificationsAllowed: true)
    static let idle = ClientActivityParams(state: .idle, idleSeconds: 45, notificationsAllowed: true)

    static func sent(_ link: ScriptedLink) -> [ClientActivityParams] {
        link.requests.compactMap {
            if case .clientActivity(let params) = $0 { params } else { nil }
        }
    }

    private func connected(_ link: ScriptedLink, connector: ScriptedConnector = ScriptedConnector(), gate: SleepGate = SleepGate(),
                           activity: ClientActivityParams? = nil) async -> DaemonStore {
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        if let activity { store.setActivity(activity) }
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        await store.activitySettled()
        return store
    }

    @Test func nothingIsSentUntilAReportIsSet() async {
        let link = ScriptedLink(welcome: Fixtures.welcome())
        let store = await connected(link)
        #expect(Self.sent(link).isEmpty)
        await store.stop()
    }

    @Test func sendsOnConnectAndOnChangeOnly() async {
        let link = ScriptedLink(welcome: Fixtures.welcome())
        let store = await connected(link, activity: Self.active)
        #expect(Self.sent(link) == [Self.active])
        store.setActivity(Self.active)
        await store.activitySettled()
        #expect(Self.sent(link) == [Self.active])
        store.setActivity(Self.idle)
        await store.activitySettled()
        #expect(Self.sent(link) == [Self.active, Self.idle])
        await store.stop()
    }

    @Test func aRefreshResendsTheSameReport() async {
        let link = ScriptedLink(welcome: Fixtures.welcome())
        let store = await connected(link, activity: Self.active)
        store.setActivity(Self.active, refresh: true)
        await store.activitySettled()
        #expect(Self.sent(link) == [Self.active, Self.active])
        await store.stop()
    }

    @Test func resendsOnEveryConnect() async {
        let first = ScriptedLink(welcome: Fixtures.welcome())
        let second = ScriptedLink(welcome: Fixtures.welcome())
        let connector = ScriptedConnector()
        let gate = SleepGate()
        let store = await connected(first, connector: connector, gate: gate, activity: Self.active)
        connector.enqueue(second)
        first.drop()
        await waitUntil { store.connection != .connected(daemonVersion: "test") }
        store.setActivity(Self.idle)
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.link as? ScriptedLink === second }
        await store.activitySettled()
        #expect(Self.sent(second) == [Self.idle])
        await store.stop()
    }
}
