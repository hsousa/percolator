import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreTests {
    static let project = Fixtures.project()
    static let main = Fixtures.session("main", in: project)

    private func makeStore(_ connector: ScriptedConnector, gate: SleepGate = SleepGate(), onVersionMismatch: (@Sendable (MismatchInfo) async -> Bool)? = nil) -> DaemonStore {
        DaemonStore(connector: connector, sleep: gate.sleeper, onVersionMismatch: onVersionMismatch)
    }

    @Test(.timeLimit(.minutes(1)))
    func adoptsTheWelcomeSnapshot() async {
        let connector = ScriptedConnector()
        connector.enqueue(ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main], seq: 5)))
        let store = makeStore(connector)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(store.projects == [Self.project])
        #expect(store.session(Self.main.id) == Self.main)
        #expect(store.hostID == Fixtures.host)
        #expect(store.lastSeq == 5)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func appliesEventsInOrderAndIgnoresOnesTheSnapshotAlreadyCovers() async {
        var renamed = Self.main
        renamed.name = "renamed"
        var stale = Self.main
        stale.name = "stale"
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main], seq: 5))
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = makeStore(connector)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        link.emit(5, .sessionUpserted(stale))
        link.emit(6, .sessionUpserted(renamed))
        await waitUntil { store.lastSeq == 6 }
        #expect(store.session(Self.main.id)?.name == "renamed")
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func sessionsWithEqualCreationTimesAreOrderedByID() async {
        let project = Project(id: ProjectID(host: Fixtures.host, local: "p-a"), name: "same", path: "/tmp/a", isGitRepository: true)
        let first = Fixtures.session("first", in: project, created: 7)
        let second = Fixtures.session("second", in: project, created: 7)
        let third = Fixtures.session("third", in: project, created: 7)
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [third, first], seq: 1))
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = makeStore(connector)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        link.emit(2, .sessionUpserted(second))
        await waitUntil { store.lastSeq == 2 }
        #expect(store.sessions.map(\.name) == ["first", "second", "third"])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anUpsertedNewProjectIsAppendedAfterTheWelcomeOnes() async {
        let existing = Project(id: ProjectID(host: Fixtures.host, local: "p-b"), name: "same", path: "/tmp/b", isGitRepository: true)
        let added = Project(id: ProjectID(host: Fixtures.host, local: "p-a"), name: "same", path: "/tmp/a", isGitRepository: true)
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [existing], seq: 1))
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = makeStore(connector)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        link.emit(2, .projectUpserted(added))
        await waitUntil { store.lastSeq == 2 }
        #expect(store.projects.map(\.id) == [existing.id, added.id])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aNewProjectAndSessionAppearAndTheProjectIsAppendedUntilTheDaemonOrdersIt() async {
        let beta = Fixtures.project("beta")
        let alpha = Fixtures.project("alpha")
        let extra = Fixtures.session("extra", in: alpha)
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [beta], seq: 1))
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = makeStore(connector)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        link.emit(2, .projectUpserted(alpha))
        link.emit(3, .sessionUpserted(extra))
        await waitUntil { store.lastSeq == 3 }
        #expect(store.projects.map(\.name) == ["beta", "alpha"])
        #expect(store.sessions == [extra])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func keepsStaleStateWhileReconnectingThenReplacesItFromTheNewWelcome() async {
        let other = Fixtures.session("other", in: Self.project, created: 1)
        let first = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main], seq: 3))
        let second = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [other], seq: 9))
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let gate = SleepGate()
        let store = makeStore(connector, gate: gate)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }

        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        #expect(store.session(Self.main.id) != nil)

        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.lastSeq == 9 }
        #expect(store.session(Self.main.id) == nil)
        #expect(store.session(other.id) == other)
        #expect(gate.durations == [Backoff.standard.delay(forAttempt: 1)])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func followsTheDaemonEpochAcrossAReconnectToARestartedDaemon() async {
        let first = ScriptedLink(welcome: Fixtures.welcome(seq: 40, epoch: "run-1"))
        let second = ScriptedLink(welcome: Fixtures.welcome(seq: 2, epoch: "run-2"))
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let gate = SleepGate()
        let store = makeStore(connector, gate: gate)
        #expect(store.epoch == nil)
        store.start()
        await waitUntil { store.epoch == "run-1" && store.lastSeq == 40 }

        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        #expect(store.epoch == "run-1")

        gate.release()
        await waitUntil { store.epoch == "run-2" && store.lastSeq == 2 }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func keepsTheEpochWhenReconnectingToTheSameDaemonRun() async {
        let first = ScriptedLink(welcome: Fixtures.welcome(seq: 5, epoch: "run-1"))
        let second = ScriptedLink(welcome: Fixtures.welcome(seq: 9, epoch: "run-1"))
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let gate = SleepGate()
        let store = makeStore(connector, gate: gate)
        store.start()
        await waitUntil { store.epoch == "run-1" && store.lastSeq == 5 }
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.lastSeq == 9 }
        #expect(store.epoch == "run-1")
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aDaemonWithoutAnEpochLeavesItNil() async {
        let connector = ScriptedConnector()
        connector.enqueue(ScriptedLink(welcome: Fixtures.welcome(seq: 1)))
        let store = makeStore(connector)
        store.start()
        await waitUntil { store.lastSeq == 1 }
        #expect(store.epoch == nil)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func failedAttemptsBackOffAndASuccessResetsTheCount() async {
        let connector = ScriptedConnector()
        for _ in 0 ..< 3 { connector.enqueue(failure: ClientError.connectionClosed) }
        connector.enqueue(ScriptedLink(welcome: Fixtures.welcome()))
        let gate = SleepGate()
        let store = makeStore(connector, gate: gate)
        store.start()
        for _ in 0 ..< 3 { gate.release() }
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(gate.durations == [.milliseconds(500), .seconds(1), .seconds(2)])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aVersionMismatchIsReportedAndTheHookRunsBeforeTheRetry() async {
        let hookCalls = CallCounter()
        let connector = ScriptedConnector()
        connector.enqueue(failure: ProtocolError(code: .versionMismatch, message: "old daemon"))
        connector.enqueue(ScriptedLink(welcome: Fixtures.welcome()))
        let gate = SleepGate()
        let store = makeStore(connector, gate: gate, onVersionMismatch: { _ in hookCalls.increment(); return true })
        store.start()
        // `connection` flips before the hook is awaited, so wait for the hook itself.
        await waitUntil { store.connection == .versionMismatch && hookCalls.value == 1 }
        #expect(hookCalls.value == 1)
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func theMismatchHookRunsOncePerStreakAndAPersistingMismatchIsFlagged() async {
        let hookCalls = CallCounter()
        let connector = ScriptedConnector()
        for _ in 0 ..< 3 { connector.enqueue(failure: ProtocolError(code: .versionMismatch, message: "protocol 9")) }
        connector.enqueue(ScriptedLink(welcome: Fixtures.welcome()))
        let gate = SleepGate()
        let store = makeStore(connector, gate: gate, onVersionMismatch: { _ in hookCalls.increment(); return true })
        store.start()
        await waitUntil { store.connection == .versionMismatch }
        #expect(!store.mismatchPersists)
        gate.release()
        await waitUntil { store.mismatchPersists }
        #expect(store.mismatch?.message == "protocol 9")
        #expect(!store.awaitingReplace)
        gate.release()
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(hookCalls.value == 1)
        #expect(!store.mismatchPersists)
        #expect(store.mismatch == nil)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aNewMismatchStreakAfterAConnectionRunsTheHookAgain() async {
        let hookCalls = CallCounter()
        let first = ScriptedLink(welcome: Fixtures.welcome())
        let connector = ScriptedConnector()
        connector.enqueue(failure: ProtocolError(code: .versionMismatch, message: "a"))
        connector.enqueue(first)
        connector.enqueue(failure: ProtocolError(code: .versionMismatch, message: "b"))
        connector.enqueue(ScriptedLink(welcome: Fixtures.welcome()))
        let gate = SleepGate()
        let store = makeStore(connector, gate: gate, onVersionMismatch: { _ in hookCalls.increment(); return true })
        store.start()
        await waitUntil { store.connection == .versionMismatch }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        first.drop()
        await waitUntil { if case .reconnecting = store.connection { true } else { false } }
        gate.release()
        await waitUntil { store.connection == .versionMismatch }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(hookCalls.value == 2)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aDeclinedReplaceAwaitsThePersonAndNeverBecomesPersisting() async {
        let hookCalls = CallCounter()
        let connector = ScriptedConnector()
        for n in 1 ... 3 { connector.enqueue(failure: ProtocolError(code: .versionMismatch, message: "busy \(n)")) }
        let gate = SleepGate()
        let store = makeStore(connector, gate: gate, onVersionMismatch: { _ in hookCalls.increment(); return false })
        store.start()
        await waitUntil { store.awaitingReplace }
        #expect(!store.mismatchPersists)
        gate.release()
        gate.release()
        // The flags are set in the same main-actor turn as `mismatch`: the third mismatch is fully handled.
        await waitUntil { store.mismatch?.message == "busy 3" }
        #expect(store.connection == .versionMismatch)
        #expect(store.awaitingReplace)
        #expect(!store.mismatchPersists)
        #expect(hookCalls.value == 1)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func theHookGetsTheMismatchDetailsTheDaemonSent() async {
        let received = MismatchRecorder()
        let details = VersionMismatch(daemonVersion: "0.1.0", protocolVersion: 25, runningTerminals: 2, busyAgents: 0)
        let connector = ScriptedConnector()
        connector.enqueue(failure: ProtocolError(code: .versionMismatch, message: "m", mismatch: details))
        let gate = SleepGate()
        let store = makeStore(connector, gate: gate, onVersionMismatch: { info in received.record(info); return false })
        store.start()
        await waitUntil { store.awaitingReplace }
        let expected = MismatchInfo(message: "m", details: details)
        #expect(received.values == [expected])
        #expect(store.mismatch == expected)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aConnectEndsADeclinedStreakAndTheNextStreakAsksAgain() async {
        let hookCalls = CallCounter()
        let first = ScriptedLink(welcome: Fixtures.welcome())
        let connector = ScriptedConnector()
        connector.enqueue(failure: ProtocolError(code: .versionMismatch, message: "a"))
        connector.enqueue(first)
        connector.enqueue(failure: ProtocolError(code: .versionMismatch, message: "b"))
        let gate = SleepGate()
        let store = makeStore(connector, gate: gate, onVersionMismatch: { _ in hookCalls.increment(); return false })
        store.start()
        await waitUntil { store.awaitingReplace }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(!store.awaitingReplace)
        #expect(store.mismatch == nil)
        first.drop()
        await waitUntil { if case .reconnecting = store.connection { true } else { false } }
        gate.release()
        await waitUntil { store.awaitingReplace }
        #expect(store.mismatch?.message == "b")
        #expect(hookCalls.value == 2)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func stopClearsADeclinedMismatch() async {
        let connector = ScriptedConnector()
        connector.enqueue(failure: ProtocolError(code: .versionMismatch, message: "m"))
        let store = makeStore(connector, onVersionMismatch: { _ in false })
        store.start()
        await waitUntil { store.awaitingReplace }
        await store.stop()
        #expect(!store.awaitingReplace)
        #expect(store.mismatch == nil)
        #expect(store.connection == .connecting)
    }

    @Test(.timeLimit(.minutes(1)))
    func withoutAHookAMismatchSetsNeitherFlag() async {
        let connector = ScriptedConnector()
        for n in 1 ... 2 { connector.enqueue(failure: ProtocolError(code: .versionMismatch, message: "m\(n)")) }
        let gate = SleepGate()
        let store = makeStore(connector, gate: gate)
        store.start()
        await waitUntil { store.mismatch?.message == "m1" }
        #expect(!store.awaitingReplace)
        #expect(!store.mismatchPersists)
        gate.release()
        await waitUntil { store.mismatch?.message == "m2" }
        #expect(!store.awaitingReplace)
        #expect(!store.mismatchPersists)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func intentsFailWhileDisconnected() async {
        let store = makeStore(ScriptedConnector())
        await #expect(throws: ClientError.connectionClosed) { _ = try await store.addProject(path: "/x") }
    }

    @Test(.timeLimit(.minutes(1)))
    func anIntentReturnsTheDaemonsAnswerAndInsertsItOnlyIfTheEventHasNotArrived() async throws {
        let created = Fixtures.session("created", in: Self.project)
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], seq: 1)) { request in
            if case .sessionCreate = request { return .sessionCreated(SessionCreated(session: created)) }
            return .accepted
        }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = makeStore(connector)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }

        let session = try await store.createSession(projectID: Self.project.id, name: "created", workspace: .root).session
        #expect(session == created)
        #expect(store.session(created.id) == created)

        var newer = created
        newer.name = "newer"
        link.emit(2, .sessionUpserted(newer))
        await waitUntil { store.session(created.id)?.name == "newer" }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailureAnswerIsThrownAndLayoutOpsAreSentAsLayoutApply() async throws {
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main], seq: 1)) { request in
            if case .layoutApply = request { return .failure(ProtocolError(code: .notFound, message: "nope")) }
            return .accepted
        }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = makeStore(connector)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }

        await #expect(throws: ProtocolError.self) { try await store.applyLayout(.openTab(.diff, in: .main, at: nil), to: Self.main.id) }
        #expect(link.intents.last == .layoutApply(LayoutApplyParams(sessionID: Self.main.id, op: .openTab(.diff, in: .main, at: nil))))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func applyLayoutBatchSendsOneRequest() async {
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.main], seq: 1)) { request in
            if case .layoutApply = request { return .failure(ProtocolError(code: .notFound, message: "nope")) }
            return .accepted
        }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = makeStore(connector)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }

        let ops: [LayoutOp] = [.openTab(.diff, in: .main, at: nil), .setCollapsed(.side, false)]
        await #expect(throws: ProtocolError.self) { try await store.applyLayout(ops, to: Self.main.id) }
        #expect(link.intents.filter { if case .layoutApply = $0 { true } else { false } }.count == 1)
        #expect(link.intents.last == .layoutApply(LayoutApplyParams(sessionID: Self.main.id, ops: ops)))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppingClosesTheLinkAndLeavesTheStoreIdle() async {
        let link = ScriptedLink(welcome: Fixtures.welcome())
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = makeStore(connector)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        await store.stop()
        #expect(store.link == nil)
        #expect(link.closed)
        #expect(store.connection == .connecting)
    }
}

/// Records the store's `connection` each time the store is about to connect.
struct SpyConnector: DaemonConnecting {
    let inner: ScriptedConnector
    let onConnect: @Sendable () async -> Void
    func connect() async throws -> any DaemonLink {
        await onConnect()
        return try await inner.connect()
    }
}

extension DaemonStoreTests {
    @Test(.timeLimit(.minutes(1)))
    func aPersistingVersionMismatchNeverShowsReconnecting() async {
        let inner = ScriptedConnector()
        for _ in 0 ..< 3 { inner.enqueue(failure: ProtocolError(code: .versionMismatch, message: "old")) }
        inner.enqueue(ScriptedLink(welcome: Fixtures.welcome()))
        let gate = SleepGate()
        let seen = Mutex<[DaemonStore.Connection]>([])
        let box = Mutex<DaemonStore?>(nil)
        let spy = SpyConnector(inner: inner) {
            let connection = await MainActor.run { box.withLock { $0 }?.connection }
            if let connection { seen.withLock { $0.append(connection) } }
        }
        let store = DaemonStore(connector: spy, sleep: gate.sleeper)
        box.withLock { $0 = store }
        store.start()
        await waitUntil { store.connection == .versionMismatch }
        gate.release()
        gate.release()
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        // The 2nd to 4th connects start after a mismatch; the state must still read versionMismatch.
        #expect(seen.withLock { $0 }.dropFirst().allSatisfy { $0 == .versionMismatch || $0 == .connected(daemonVersion: "test") })
        #expect(seen.withLock { $0 }.count == 4)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aConnectThenDropLoopKeepsBackingOffEvenWhenEventsArrive() async {
        let links = (0 ..< 3).map { _ in ScriptedLink(welcome: Fixtures.welcome()) }
        let connector = ScriptedConnector()
        for link in links { connector.enqueue(link) }
        let gate = SleepGate()
        let store = makeStore(connector, gate: gate)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        links[0].drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        links[1].drop()
        await waitUntil { store.connection == .reconnecting(attempt: 2) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        // An event on a link that then drops at once is not stability.
        links[2].emit(1, .projectUpserted(Self.project))
        await waitUntil { store.lastSeq == 1 }
        links[2].drop()
        await waitUntil { store.connection == .reconnecting(attempt: 3) }
        #expect(gate.durations.prefix(2) == [.milliseconds(500), .seconds(1)])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aLinkThatStaysUpForTheStableIntervalResetsTheBackoff() async {
        let links = (0 ..< 3).map { _ in ScriptedLink(welcome: Fixtures.welcome()) }
        let connector = ScriptedConnector()
        for link in links { connector.enqueue(link) }
        let gate = SleepGate()
        let clock = TestClock()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper, stableAfter: .seconds(10), now: clock.now)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        links[0].drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        links[1].drop()
        await waitUntil { store.connection == .reconnecting(attempt: 2) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        clock.advance(.seconds(10))
        links[2].drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        // The sleep is noted off the main actor, after the state changes.
        await waitUntil { gate.durations.count == 3 }
        #expect(gate.durations == [.milliseconds(500), .seconds(1), .milliseconds(500)])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aLinkJustShortOfTheStableIntervalDoesNotResetTheBackoff() async {
        let links = (0 ..< 2).map { _ in ScriptedLink(welcome: Fixtures.welcome()) }
        let connector = ScriptedConnector()
        for link in links { connector.enqueue(link) }
        let gate = SleepGate()
        let clock = TestClock()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper, stableAfter: .seconds(10), now: clock.now)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        links[0].drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        clock.advance(.seconds(9))
        links[1].drop()
        await waitUntil { store.connection == .reconnecting(attempt: 2) }
        await store.stop()
    }
}

/// A manual clock for `DaemonStore(now:)`.
final class TestClock: Sendable {
    private let base = ContinuousClock.now
    private let elapsed = Mutex<Duration>(.zero)
    var now: @Sendable () -> ContinuousClock.Instant { { [self] in base.advanced(by: elapsed.withLock { $0 }) } }
    func advance(_ by: Duration) { elapsed.withLock { $0 += by } }
}

final class CallCounter: Sendable {
    private let count = Mutex(0)
    var value: Int { count.withLock { $0 } }
    func increment() { count.withLock { $0 += 1 } }
}

/// What a mismatch hook was given, in order.
final class MismatchRecorder: Sendable {
    private let received = Mutex<[MismatchInfo]>([])
    var values: [MismatchInfo] { received.withLock { $0 } }
    func record(_ info: MismatchInfo) { received.withLock { $0.append(info) } }
}
