import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreBlockedTests {
    private static let mismatch = RemoteTrustError.hostKeyMismatch(expected: "old", actual: "new")

    private func isBlocked(_ store: DaemonStore) -> Bool {
        if case .blocked = store.connection { true } else { false }
    }

    @Test(.timeLimit(.minutes(1)))
    func aPermanentErrorBlocksWithoutRetrying() async throws {
        let connector = ScriptedConnector()
        connector.enqueue(failure: Self.mismatch)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { isBlocked(store) }
        #expect(store.connection == .blocked(reason: String(describing: Self.mismatch)))
        #expect(store.blockingError as? RemoteTrustError == Self.mismatch)
        #expect(store.link == nil)
        // The loop ended (state is set synchronously before it returns): no backoff was slept, nothing else attempted.
        #expect(!store.isRunning)
        #expect(connector.attempts == 1)
        #expect(gate.durations.isEmpty)
        await store.stop()
        #expect(store.connection == .connecting)
        #expect(store.blockingError == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func startAfterBlockedTriesAgain() async {
        let connector = ScriptedConnector()
        connector.enqueue(failure: RemoteTrustError.pairingDenied)
        connector.enqueue(ScriptedLink(welcome: Fixtures.welcome()))
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .blocked(reason: String(describing: RemoteTrustError.pairingDenied)) }
        // The person fixed it: a plain start() runs the loop again once it ended.
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(connector.attempts == 2)
        #expect(store.blockingError == nil)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func restartAfterBlockedTriesAgain() async {
        let connector = ScriptedConnector()
        connector.enqueue(failure: Self.mismatch)
        connector.enqueue(ScriptedLink(welcome: Fixtures.welcome()))
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { isBlocked(store) }
        await store.restart()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(connector.attempts == 2)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func restartWhileConnectedDropsTheLinkAndReconnects() async {
        let first = ScriptedLink(welcome: Fixtures.welcome(seq: 1))
        let second = ScriptedLink(welcome: Fixtures.welcome(seq: 7))
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.lastSeq == 1 }
        await store.restart()
        await waitUntil { store.lastSeq == 7 }
        #expect(first.closed)
        #expect(!second.closed)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRetryableErrorStillBacksOff() async {
        let connector = ScriptedConnector()
        connector.enqueue(failure: RemoteConnectError.pairingBusy)
        connector.enqueue(failure: RemoteConnectError.timedOut)
        connector.enqueue(ScriptedLink(welcome: Fixtures.welcome()))
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .reconnecting(attempt: 2) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(gate.durations == [.milliseconds(500), .seconds(1)])
        #expect(connector.attempts == 3)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aPermanentErrorAfterALostLinkBlocksAndKeepsNoLink() async {
        let first = ScriptedLink(welcome: Fixtures.welcome())
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(failure: Self.mismatch)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { isBlocked(store) }
        #expect(store.link == nil)
        #expect(first.closed)
        #expect(connector.attempts == 2)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func startWhileRunningIsANoOp() async throws {
        let connector = ScriptedConnector()
        connector.enqueue(ScriptedLink(welcome: Fixtures.welcome()))
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        store.start()
        #expect(store.loopsStarted == 1)
        #expect(connector.attempts == 1)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func startRightAfterBlockingRunsExactlyOneNewLoop() async {
        let connector = ScriptedConnector()
        connector.enqueue(failure: Self.mismatch)
        connector.enqueue(failure: RemoteTrustError.pairingDenied)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .blocked(reason: String(describing: Self.mismatch)) }
        store.start()
        store.start()
        #expect(store.loopsStarted == 2)
        await waitUntil { store.connection == .blocked(reason: String(describing: RemoteTrustError.pairingDenied)) }
        #expect(connector.attempts == 2)
        #expect(!store.isRunning)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aStartDuringAStopIsHonoured() async {
        let hold = Hold()
        let first = ScriptedLink(welcome: Fixtures.welcome(seq: 1), closeHold: hold)
        let second = ScriptedLink(welcome: Fixtures.welcome(seq: 4))
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.lastSeq == 1 }
        let stopping = Task { await store.stop() }
        await hold.arrived()
        // The stop is suspended closing the old link: a start now must win.
        store.start()
        #expect(store.isRunning)
        hold.release()
        await stopping.value
        #expect(store.isRunning)
        await waitUntil { store.lastSeq == 4 }
        #expect(store.connection == .connected(daemonVersion: "test"))
        #expect(first.closed)
        #expect(!second.closed)
        #expect(store.loopsStarted == 2)
        await store.stop()
        #expect(!store.isRunning)
        #expect(second.closed)
    }
}
