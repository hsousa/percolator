import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// #561: the store mirrors `Welcome.unverified` per link, so the app can explain person-only refusals.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreUnverifiedTests {
    nonisolated private static func welcome(seq: UInt64, unverified: Bool?) -> Welcome {
        var welcome = Fixtures.welcome(projects: [], sessions: [], seq: seq)
        welcome.unverified = unverified
        return welcome
    }

    @Test func eachLinksWelcomeDecides() async {
        let first = ScriptedLink(welcome: Self.welcome(seq: 1, unverified: true))
        let second = ScriptedLink(welcome: Self.welcome(seq: 2, unverified: nil))
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        #expect(!store.isUnverified)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(store.isUnverified)

        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.lastSeq == 2 }
        #expect(!store.isUnverified)
        await store.stop()
    }

    @Test func stoppingForgetsIt() async {
        let connector = ScriptedConnector()
        connector.enqueue(ScriptedLink(welcome: Self.welcome(seq: 1, unverified: true)))
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.isUnverified }
        await store.stop()
        #expect(!store.isUnverified)
    }
}
