import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite struct DaemonStoreTests {
    static let project = Fixtures.project()
    static let main = Fixtures.session("main", in: project)

    private func makeStore(_ connector: ScriptedConnector, gate: SleepGate = SleepGate(), onVersionMismatch: (@Sendable () async -> Void)? = nil) -> DaemonStore {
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
    func aNewProjectAndSessionAppearAndProjectsStayNameSorted() async {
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
        #expect(store.projects.map(\.name) == ["alpha", "beta"])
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
        let store = makeStore(connector, gate: gate, onVersionMismatch: { hookCalls.increment() })
        store.start()
        await waitUntil { store.connection == .versionMismatch }
        #expect(hookCalls.value == 1)
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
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
            if case .sessionCreate = request { return .session(created) }
            return .accepted
        }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = makeStore(connector)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }

        let session = try await store.createSession(projectID: Self.project.id, name: "created", workspace: .root)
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
        #expect(link.requests.last == .layoutApply(LayoutApplyParams(sessionID: Self.main.id, op: .openTab(.diff, in: .main, at: nil))))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppingClosesTheLinkAndLeavesTheStoreIdle() async {
        let connector = ScriptedConnector()
        connector.enqueue(ScriptedLink(welcome: Fixtures.welcome()))
        let store = makeStore(connector)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        await store.stop()
        #expect(store.link == nil)
    }
}

final class CallCounter: Sendable {
    private let count = Mutex(0)
    var value: Int { count.withLock { $0 } }
    func increment() { count.withLock { $0 += 1 } }
}
