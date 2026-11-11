import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// "Restart when idle" in the store (#494, ADR 0006): the mirror of a connected daemon's drain, the requests, and the
/// mismatch path asking an older daemon to restart once idle instead of replacing it.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreDrainTests {
    private static let session = SessionID(host: Fixtures.host, local: "s")
    private static let drain = DaemonDrain(action: .restart, blockers: [DrainBlocker(kind: .turn, sessionID: session)])

    /// The daemons here speak this build's protocol (the first that drains); the stores stand in a newer app.
    private static let newerApp = ProtocolVersion.current + 1

    private static func mismatch(terminals: Int? = 0, busy: Int? = 1, protocolVersion: Int = ProtocolVersion.current, drain: DaemonDrain? = nil) -> ProtocolError {
        let details = terminals.map { VersionMismatch(daemonVersion: "old", protocolVersion: protocolVersion, runningTerminals: $0, busyAgents: busy, drain: drain) }
        return ProtocolError(code: .versionMismatch, message: "old", mismatch: details)
    }

    /// A local store (it has a replace hook) of a newer app.
    private func localStore(_ connector: ScriptedConnector, gate: SleepGate = SleepGate(), hook: @escaping @Sendable (MismatchInfo) async -> Bool) -> DaemonStore {
        let store = DaemonStore(connector: connector, sleep: gate.sleeper, onVersionMismatch: hook)
        store.appProtocol = Self.newerApp
        return store
    }

    // MARK: Connected

    @Test func theWelcomeAndTheEventMirrorTheDrain() async throws {
        let welcome = Welcome(
            protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: Fixtures.host,
            snapshot: Snapshot(projects: [], sessions: [], drain: Self.drain), seq: 0)
        let link = ScriptedLink(welcome: welcome)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(store.drain == Self.drain)
        link.emit(1, .daemonDrain(DaemonDrainEvent(drain: nil)))
        await waitUntil { store.drain == nil }
        let idle = DaemonDrain(action: .quit, blockers: [])
        link.emit(2, .daemonDrain(DaemonDrainEvent(drain: idle)))
        await waitUntil { store.drain == idle }
        await store.stop()
    }

    @Test func shutdownWhenIdleAndCancelAreSent() async throws {
        let link = ScriptedLink(welcome: Fixtures.welcome())
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        try await store.shutdownDaemon(restart: true, whenIdle: true)
        try await store.cancelDrain()
        try await store.shutdownDaemon(restart: false)
        #expect(link.requests.filter { $0.method.hasPrefix("daemon.") } == [
            .daemonShutdown(DaemonShutdownParams(restart: true, whenIdle: true)),
            .daemonCancelDrain,
            .daemonShutdown(DaemonShutdownParams(restart: false)),
        ])
        await store.stop()
    }

    // MARK: Mismatch

    @Test func anOlderDaemonWithoutTerminalsIsAskedToRestartWhenIdleWithoutTheHook() async {
        let hookCalls = CallCounter()
        let connector = ScriptedConnector()
        connector.enqueue(failure: Self.mismatch())
        connector.enqueue(failure: Self.mismatch(drain: Self.drain))
        connector.enqueue(ScriptedLink(welcome: Fixtures.welcome()))
        let gate = SleepGate()
        let store = localStore(connector, gate: gate) { _ in hookCalls.increment(); return true }
        store.start()
        // The ask goes at once; the answer carries the drain, followed every `drainPollInterval`.
        await waitUntil { store.mismatch?.drain == Self.drain }
        #expect(connector.restartWhenIdleFlags == [false, true])
        #expect(!store.awaitingReplace)
        await waitUntil { gate.durations.count == 1 }
        #expect(gate.durations == [DaemonStore.drainPollInterval])
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        // Asked once: later hellos only read progress (a cancel from a same-version client sticks).
        #expect(connector.restartWhenIdleFlags == [false, true, false])
        #expect(hookCalls.value == 0)
        #expect(store.mismatch == nil)
        await store.stop()
    }

    @Test func anIdleOrEndedDrainHandsTheDaemonToTheHook() async {
        let received = MismatchRecorder()
        let connector = ScriptedConnector()
        let idle = DaemonDrain(action: .restart, blockers: [])
        connector.enqueue(failure: Self.mismatch())
        connector.enqueue(failure: Self.mismatch(drain: Self.drain))
        connector.enqueue(failure: Self.mismatch(drain: idle))
        let gate = SleepGate()
        // Declines, so the store's `awaitingReplace` says the hook ran.
        let store = localStore(connector, gate: gate) { info in received.record(info); return false }
        store.start()
        await waitUntil { store.mismatch?.drain == Self.drain }
        gate.release()
        // Idle: the hook decides (the app's replaces it from this copy: its own restart may run another copy's binary).
        await waitUntil { store.awaitingReplace }
        #expect(received.values.count == 1)
        #expect(received.values.first?.drain == idle)
        #expect(DaemonReplacePolicy.mayReplaceAutomatically(received.values.first?.details, appProtocol: Self.newerApp))
        #expect(connector.restartWhenIdleFlags == [false, true, false])
        await store.stop()
    }

    @Test func aDaemonThatDoesNotDrainGetsTheHookAsBefore() async {
        let hookCalls = CallCounter()
        let connector = ScriptedConnector()
        connector.enqueue(failure: Self.mismatch())
        // Asked, but no drain in the answer (it can't stop by request).
        connector.enqueue(failure: Self.mismatch())
        let store = localStore(connector) { _ in hookCalls.increment(); return false }
        store.start()
        await waitUntil { store.awaitingReplace }
        #expect(connector.restartWhenIdleFlags == [false, true])
        #expect(hookCalls.value == 1)
        await store.stop()
    }

    @Test(arguments: [
        (Optional(2), ProtocolVersion.current), (nil, ProtocolVersion.current), (Optional(0), ProtocolVersion.current + 2),
        (Optional(0), DaemonDrain.firstProtocol - 1),
    ])
    func terminalsUnknownCountsANewerOrAnOldDaemonLeaveItToThePerson(terminals: Int?, version: Int) async {
        let connector = ScriptedConnector()
        connector.enqueue(failure: Self.mismatch(terminals: terminals, protocolVersion: version))
        let store = localStore(connector) { _ in false }
        store.start()
        await waitUntil { store.awaitingReplace }
        #expect(connector.restartWhenIdleFlags == [false])
        await store.stop()
    }

    @Test func thePersonsRestartWhenIdleAsksAtOnce() async {
        let connector = ScriptedConnector()
        connector.enqueue(failure: Self.mismatch(terminals: 3))
        connector.enqueue(failure: Self.mismatch(terminals: 3, drain: Self.drain))
        let store = localStore(connector) { _ in false }
        store.start()
        await waitUntil { store.awaitingReplace }
        await store.requestRestartWhenIdle()
        await waitUntil { store.mismatch?.drain == Self.drain }
        #expect(connector.restartWhenIdleFlags == [false, true])
        #expect(!store.awaitingReplace)
        await store.stop()
    }

    @Test func aRemoteStoreNeverAsks() async {
        let connector = ScriptedConnector()
        connector.enqueue(failure: Self.mismatch())
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.appProtocol = Self.newerApp
        store.start()
        await waitUntil { store.connection == .versionMismatch }
        await waitUntil { connector.attempts == 1 }
        #expect(connector.restartWhenIdleFlags == [false])
        await store.stop()
    }

    @Test func thePolicyAsksOnlyAnOlderDaemonThatDrainsAndHasNoTerminals() {
        let first = DaemonDrain.firstProtocol
        func details(_ terminals: Int?, _ version: Int) -> VersionMismatch {
            VersionMismatch(daemonVersion: "d", protocolVersion: version, runningTerminals: terminals, busyAgents: 4)
        }
        #expect(DaemonReplacePolicy.mayRequestDrainAutomatically(details(0, first), appProtocol: first + 1))
        #expect(!DaemonReplacePolicy.mayRequestDrainAutomatically(details(1, first), appProtocol: first + 1))
        #expect(!DaemonReplacePolicy.mayRequestDrainAutomatically(details(nil, first), appProtocol: first + 1))
        #expect(!DaemonReplacePolicy.mayRequestDrainAutomatically(details(0, first + 1), appProtocol: first + 1))
        #expect(!DaemonReplacePolicy.mayRequestDrainAutomatically(details(0, first + 2), appProtocol: first + 1))
        #expect(!DaemonReplacePolicy.mayRequestDrainAutomatically(details(0, first - 1), appProtocol: first + 1))
        #expect(!DaemonReplacePolicy.mayRequestDrainAutomatically(nil, appProtocol: first + 1))
        // The person may ask with terminals running; still never a newer or too old daemon.
        #expect(DaemonReplacePolicy.canRequestDrain(details(3, first), appProtocol: first + 1))
        #expect(!DaemonReplacePolicy.canRequestDrain(details(3, first - 1), appProtocol: first + 1))
        #expect(!DaemonReplacePolicy.canRequestDrain(details(3, first + 1), appProtocol: first + 1))
        #expect(!DaemonReplacePolicy.canRequestDrain(nil, appProtocol: first + 1))
        // An idle drain is replaced whatever runs; a busy one or a newer daemon never.
        var idle = details(3, first)
        idle.drain = DaemonDrain(action: .restart, blockers: [])
        #expect(DaemonReplacePolicy.mayReplaceAutomatically(idle, appProtocol: first + 1))
        idle.drain = DaemonDrain(action: .restart, blockers: [DrainBlocker(kind: .task, sessionID: Self.session)])
        #expect(!DaemonReplacePolicy.mayReplaceAutomatically(idle, appProtocol: first + 1))
        idle.drain = DaemonDrain(action: .restart, blockers: [])
        #expect(!DaemonReplacePolicy.mayReplaceAutomatically(idle, appProtocol: first))
    }
}
