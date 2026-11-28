import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// A silently dead link (#842): the store checks it on demand and redials at once; a redial sleeping out its backoff
/// can be cut short.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreLivenessTests {
    private func isConnected(_ store: DaemonStore) -> Bool {
        if case .connected = store.connection { true } else { false }
    }

    @Test func aDeadLinkIsClosedAndRedialledWithoutBackoff() async {
        let connector = ScriptedConnector()
        let dead = ScriptedLink(welcome: Fixtures.welcome(seq: 1))
        dead.answersChecks = false
        connector.enqueue(dead)
        connector.enqueue(ScriptedLink(welcome: Fixtures.welcome(seq: 2)))
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { isConnected(store) && store.lastSeq == 1 }
        await store.checkLink()
        await waitUntil { store.lastSeq == 2 && isConnected(store) }
        #expect(dead.closed)
        #expect(connector.attempts == 2)
        await store.stop()
    }

    /// The transport ending is what makes the check fail, so the loop may already be sleeping its backoff when
    /// `checkLink` resumes: that sleep is cut short instead.
    @Test func aLinkThatEndedItselfDuringTheCheckStillRedialsAtOnce() async {
        let connector = ScriptedConnector()
        let dead = ScriptedLink(welcome: Fixtures.welcome(seq: 1))
        dead.answersChecks = false
        connector.enqueue(dead)
        connector.enqueue(ScriptedLink(welcome: Fixtures.welcome(seq: 2)))
        let gate = SleepGate() // never released: only a cut-short backoff gets the second link
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { isConnected(store) && store.lastSeq == 1 }
        await store.checkLink()
        await waitUntil { store.lastSeq == 2 && isConnected(store) }
        await store.stop()
    }

    @Test func overlappingChecksAskTheLinkOnce() async {
        let connector = ScriptedConnector()
        let link = ScriptedLink(welcome: Fixtures.welcome(seq: 1))
        let hold = Hold()
        link.checkHold = hold
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { isConnected(store) }
        let first = Task { await store.checkLink() }
        await hold.arrived()
        // Without the dedupe this one would park on the hold too: the deadline frees it and fails the test.
        await withDeadline("second check", { await store.checkLink() }, unpark: { hold.unpark() })
        hold.release()
        await first.value
        #expect(link.checkCount == 1)
        await store.stop()
    }

    @Test func aLiveLinkIsLeftAlone() async {
        let connector = ScriptedConnector()
        let link = ScriptedLink(welcome: Fixtures.welcome(seq: 1))
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { isConnected(store) }
        await store.checkLink()
        #expect(link.checkCount == 1)
        #expect(!link.closed)
        #expect(connector.attempts == 1)
        await store.stop()
    }

    @Test func checkingWithoutALinkDoesNothing() async {
        let store = DaemonStore(connector: ScriptedConnector(), sleep: SleepGate().sleeper)
        await store.checkLink()
        #expect(store.link == nil)
    }

    /// A check that finds the link dead must not leave a stale "skip the next backoff" behind for a later, ordinary drop.
    @Test func theSkippedBackoffIsUsedOnlyOnce() async {
        let connector = ScriptedConnector()
        let dead = ScriptedLink(welcome: Fixtures.welcome(seq: 1))
        dead.answersChecks = false
        connector.enqueue(dead)
        let second = ScriptedLink(welcome: Fixtures.welcome(seq: 2))
        connector.enqueue(second)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { isConnected(store) && store.lastSeq == 1 }
        await store.checkLink()
        await waitUntil { store.lastSeq == 2 && isConnected(store) }
        let naps = gate.durations.count // the check may have cut a backoff the dead link's redial already started
        second.drop()
        // The ordinary drop waits out its backoff: the skip was spent on the dead link.
        #expect(await waitFor { gate.durations.count > naps })
        await store.stop()
    }

    @Test func reconnectNowCutsABackoffShort() async {
        let connector = ScriptedConnector()
        connector.enqueue(failure: ClientError.connectionClosed)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        #expect(await waitFor { !gate.durations.isEmpty })
        connector.enqueue(ScriptedLink(welcome: Fixtures.welcome(seq: 4)))
        store.reconnectNow()
        await waitUntil { store.lastSeq == 4 && isConnected(store) }
        #expect(connector.attempts == 2)
        await store.stop()
    }

    @Test func reconnectNowWhileConnectedChangesNothing() async {
        let connector = ScriptedConnector()
        let link = ScriptedLink(welcome: Fixtures.welcome(seq: 1))
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { isConnected(store) }
        store.reconnectNow()
        #expect(await staysFalse(for: .milliseconds(100)) { connector.attempts > 1 || link.closed })
        await store.stop()
    }

    @Test func stoppingDuringABackoffStillEndsTheLoop() async {
        let connector = ScriptedConnector()
        connector.enqueue(failure: ClientError.connectionClosed)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        #expect(await waitFor { !gate.durations.isEmpty })
        await store.stop()
        #expect(!store.isRunning)
        #expect(connector.attempts == 1)
    }
}
