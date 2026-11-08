import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreShutdownTests {
    private func connected(_ link: ScriptedLink, gate: SleepGate = SleepGate()) async -> (DaemonStore, ScriptedConnector) {
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, connector)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func shutdownSendsTheRequest(restart: Bool) async throws {
        let link = ScriptedLink(welcome: Fixtures.welcome())
        let (store, _) = await connected(link)
        try await store.shutdownDaemon(restart: restart)
        #expect(link.intents == [.daemonShutdown(DaemonShutdownParams(restart: restart))])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusalIsThrownAndLeavesTheStateAlone() async {
        let link = ScriptedLink(welcome: Fixtures.welcome()) { request in
            if case .daemonShutdown = request { .failure(ProtocolError(code: .invalidRequest, message: "only from this Mac")) } else { .accepted }
        }
        let (store, _) = await connected(link)
        let error = await #expect(throws: ProtocolError.self) { try await store.shutdownDaemon(restart: false) }
        #expect(error?.code == .invalidRequest)
        #expect(store.connection == .connected(daemonVersion: "test"))
        #expect(store.isRunning)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anAnswerAloneDoesNotStopTheStore() async throws {
        let link = ScriptedLink(welcome: Fixtures.welcome())
        let (store, _) = await connected(link)
        try await store.shutdownDaemon(restart: false)
        #expect(store.connection == .connected(daemonVersion: "test"))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func withoutAConnectionShutdownThrows() async {
        let store = DaemonStore(connector: ScriptedConnector(), sleep: SleepGate().sleeper)
        await #expect(throws: ClientError.self) { try await store.shutdownDaemon(restart: false) }
    }

    @Test(.timeLimit(.minutes(1)))
    func aQuitNoticeStopsTheStoreWithoutReconnecting() async {
        let link = ScriptedLink(welcome: Fixtures.welcome())
        let gate = SleepGate()
        let (store, connector) = await connected(link, gate: gate)
        link.emit(1, .daemonStopping(DaemonStopping(restart: false)))
        await waitUntil { store.connection == .stopped }
        link.drop()
        await waitUntil { !store.isRunning }
        #expect(store.connection == .stopped)
        #expect(connector.attempts == 1)
        #expect(gate.durations.isEmpty)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRestartNoticeReconnects() async {
        let first = ScriptedLink(welcome: Fixtures.welcome(seq: 1))
        let second = ScriptedLink(welcome: Fixtures.welcome(seq: 9))
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.lastSeq == 1 }
        first.emit(2, .daemonStopping(DaemonStopping(restart: true)))
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.lastSeq == 9 }
        #expect(store.connection == .connected(daemonVersion: "test"))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func startAfterStoppedConnectsAgain() async {
        let first = ScriptedLink(welcome: Fixtures.welcome(seq: 1))
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(ScriptedLink(welcome: Fixtures.welcome(seq: 5)))
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.lastSeq == 1 }
        first.emit(2, .daemonStopping(DaemonStopping(restart: false)))
        first.drop()
        await waitUntil { !store.isRunning }
        store.start()
        await waitUntil { store.lastSeq == 5 }
        #expect(store.connection == .connected(daemonVersion: "test"))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func restartAfterStoppedConnectsAgain() async {
        let first = ScriptedLink(welcome: Fixtures.welcome(seq: 1))
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(ScriptedLink(welcome: Fixtures.welcome(seq: 5)))
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.lastSeq == 1 }
        first.emit(2, .daemonStopping(DaemonStopping(restart: false)))
        first.drop()
        await waitUntil { store.connection == .stopped && !store.isRunning }
        await store.restart()
        await waitUntil { store.lastSeq == 5 }
        await store.stop()
    }

    /// A stale notice must not follow the store into its next connection.
    @Test(.timeLimit(.minutes(1)))
    func aNewConnectionForgetsAnEarlierQuitNotice() async {
        let first = ScriptedLink(welcome: Fixtures.welcome(seq: 1))
        let second = ScriptedLink(welcome: Fixtures.welcome(seq: 5))
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.lastSeq == 1 }
        first.emit(2, .daemonStopping(DaemonStopping(restart: false)))
        first.drop()
        await waitUntil { !store.isRunning }
        store.start()
        await waitUntil { store.lastSeq == 5 }
        second.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        #expect(store.isRunning)
        await store.stop()
    }

    /// A quit notice, then `stop()` before the loop ended: the flag must not leak into the next connection
    /// (`adopt` clears it; it is the only clear, since the flag is per link).
    @Test(.timeLimit(.minutes(1)))
    func stopClearsAPendingQuitNotice() async {
        let first = ScriptedLink(welcome: Fixtures.welcome(seq: 1))
        let second = ScriptedLink(welcome: Fixtures.welcome(seq: 5))
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.lastSeq == 1 }
        first.emit(2, .daemonStopping(DaemonStopping(restart: false)))
        await waitUntil { store.connection == .stopped }
        await store.stop()
        #expect(store.connection == .connecting)
        store.start()
        await waitUntil { store.lastSeq == 5 }
        second.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        await store.stop()
    }

}
