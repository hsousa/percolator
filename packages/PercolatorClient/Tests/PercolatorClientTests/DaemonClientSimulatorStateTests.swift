import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct DaemonClientSimulatorStateTests {
    static let host = HostID(rawValue: "h")
    static let session = SessionID(host: host, local: "s")
    static let other = SessionID(host: host, local: "other")
    /// Its subscribe is refused (`notSubscribed`: the topic wasn't joined).
    static let refused = SessionID(host: host, local: "refused")
    /// Its subscribe waits for the test's gate, then is refused.
    static let slowRefused = SessionID(host: host, local: "slow-refused")
    /// Its subscribe waits for the test's gate, then is accepted.
    static let slowAccepted = SessionID(host: host, local: "slow-accepted")
    /// Its subscribe pushes a state before the answer.
    static let early = SessionID(host: host, local: "early")
    /// Its subscribe pushes three states in a row.
    static let burst = SessionID(host: host, local: "burst")
    static let nobody = SessionID(host: host, local: "nobody")

    static func state(_ session: SessionID, _ status: SimulatorWorkerStatus) -> SimulatorState {
        SimulatorState(sessionID: session, devices: [], attached: [SimulatorDeviceState(udid: "U", status: status)])
    }

    /// Counts subscribe/unsubscribe requests.
    final class Counts: Sendable {
        let subscribes = Mutex(0), unsubscribes = Mutex(0)
        /// `simulator.subscribe`/`unsubscribe` of `session`, in the order the peer read them.
        let order = Mutex<[String]>([])
    }

    private static func connect(
        _ counts: Counts, gate: AsyncStream<Void>? = nil, unsubscribeGate: AsyncStream<Void>? = nil
    ) async throws -> (DaemonClient, @Sendable () async -> Void) {
        let path = "/tmp/percolator-sim-\(UUID().uuidString.prefix(6).lowercased()).sock"
        let (listener, peer) = try await TerminalPeer.start(path: path) { connection, id, request in
            switch request {
            case .simulatorSubscribe(let target) where target.sessionID == refused:
                try await TerminalPeer.reply(connection, id, .failure(ProtocolError(code: .notSubscribed, message: "join first")))
            case .simulatorSubscribe(let target) where target.sessionID == slowRefused:
                counts.subscribes.withLock { $0 += 1 }
                if let gate { for await _ in gate { break } }
                try await TerminalPeer.reply(connection, id, .failure(ProtocolError(code: .simulatorUnavailable, message: "no")))
            case .simulatorSubscribe(let target) where target.sessionID == slowAccepted:
                if let gate { for await _ in gate { break } }
                try await TerminalPeer.reply(connection, id, .accepted)
            case .simulatorSubscribe(let target) where target.sessionID == early:
                try await connection.send(Envelope.simulator(state(early, .running)).frame())
                try await TerminalPeer.reply(connection, id, .accepted)
            case .simulatorSubscribe(let target) where target.sessionID == burst:
                try await TerminalPeer.reply(connection, id, .accepted)
                for status in [SimulatorWorkerStatus.restarting, .fused, .running] {
                    try await connection.send(Envelope.simulator(state(burst, status)).frame())
                }
            case .simulatorSubscribe(let target):
                counts.subscribes.withLock { $0 += 1 }
                if target.sessionID == session { counts.order.withLock { $0.append("subscribe") } }
                try await TerminalPeer.reply(connection, id, .accepted)
                try await connection.send(Envelope.simulator(state(nobody, .fused)).frame())
                try await connection.send(Envelope.simulator(state(target.sessionID, .running)).frame())
            case .simulatorUnsubscribe(let target):
                counts.unsubscribes.withLock { $0 += 1 }
                if target.sessionID == session { counts.order.withLock { $0.append("unsubscribe") } }
                guard let unsubscribeGate else {
                    try await TerminalPeer.reply(connection, id, .accepted)
                    return
                }
                // Answered later, off the read loop: a request sent meanwhile is read (and recorded) at once.
                Task {
                    for await _ in unsubscribeGate { break }
                    try? await TerminalPeer.reply(connection, id, .accepted)
                }
            default:
                try await TerminalPeer.reply(connection, id, .failure(ProtocolError(code: .notFound, message: "no")))
            }
        }
        let (client, _) = try await DaemonClient.connect(socketPath: URL(fileURLWithPath: path), clientKind: .test)
        return (client, {
            await client.close()
            listener.cancel()
            peer.cancelAll()
            try? FileManager.default.removeItem(atPath: path)
        })
    }

    /// Bounded wait (5 s) on actor state.
    private static func waitFor(_ condition: @Sendable () async -> Bool) async {
        for _ in 0..<500 {
            if await condition() { return }
            do { try await Task.sleep(for: .milliseconds(10)) } catch { break }
        }
        Issue.record("condition not met in time")
    }

    @Test func twoFollowersShareOneSubscribeAndTheLastLeavingUnsubscribes() async throws {
        let counts = Counts()
        let (client, finish) = try await Self.connect(counts)
        defer { Task { await finish() } }
        let first = try await client.follow(simulators: Self.session)
        var firstStates = first.states.makeAsyncIterator()
        #expect(await firstStates.next()?.attached.first?.status == .running)
        let second = try await client.follow(simulators: Self.session)
        var secondStates = second.states.makeAsyncIterator()
        #expect(await secondStates.next()?.attached.first?.status == .running)   // the cached latest, no second subscribe
        #expect(counts.subscribes.withLock { $0 } == 1)
        await client.unfollow(simulators: Self.session, id: first.id)
        #expect(await firstStates.next() == nil)
        #expect(counts.unsubscribes.withLock { $0 } == 0)
        await client.unfollow(simulators: Self.session, id: second.id)
        #expect(await secondStates.next() == nil)
        #expect(counts.unsubscribes.withLock { $0 } == 1)
        #expect(await client.simulatorFollowers[Self.session] == nil)
    }

    @Test func aFollowAfterTheLastUnfollowSubscribesAgain() async throws {
        let counts = Counts()
        let (client, finish) = try await Self.connect(counts)
        defer { Task { await finish() } }
        let first = try await client.follow(simulators: Self.session)
        await client.unfollow(simulators: Self.session, id: first.id)
        let again = try await client.follow(simulators: Self.session)
        var states = again.states.makeAsyncIterator()
        #expect(await states.next()?.sessionID == Self.session)
        #expect(counts.subscribes.withLock { $0 } == 2)
        #expect(counts.unsubscribes.withLock { $0 } == 1)
    }

    @Test func aFollowDuringTheLastUnsubscribeSubscribesOnlyAfterIt() async throws {
        let counts = Counts()
        let gate = AsyncStream.makeStream(of: Void.self)
        let (client, finish) = try await Self.connect(counts, unsubscribeGate: gate.stream)
        defer { Task { await finish() } }
        let first = try await client.follow(simulators: Self.session)
        let leaving = Task { await client.unfollow(simulators: Self.session, id: first.id) }
        await Self.waitFor { counts.unsubscribes.withLock { $0 } == 1 }
        let joining = Task { try await client.follow(simulators: Self.session) }
        await Self.waitFor { await client.simulatorFollowers[Self.session] != nil }
        // A subscribe sent now would reach the peer while the unsubscribe is still unanswered.
        try await Task.sleep(for: .milliseconds(200))
        #expect(counts.order.withLock { $0 } == ["subscribe", "unsubscribe"])
        gate.continuation.yield()
        let follow = try await joining.value
        await leaving.value
        #expect(counts.order.withLock { $0 } == ["subscribe", "unsubscribe", "subscribe"])
        var states = follow.states.makeAsyncIterator()
        #expect(await states.next() == Self.state(Self.session, .running))
    }

    @Test func unfollowingAnUnknownIDDoesNothing() async throws {
        let counts = Counts()
        let (client, finish) = try await Self.connect(counts)
        defer { Task { await finish() } }
        let follow = try await client.follow(simulators: Self.session)
        await client.unfollow(simulators: Self.session, id: UUID())
        await client.unfollow(simulators: Self.other, id: follow.id)
        #expect(counts.unsubscribes.withLock { $0 } == 0)
        #expect(await client.simulatorFollowers[Self.session]?.streams.count == 1)
    }

    @Test func aPushBeforeTheAnswerIsKept() async throws {
        let (client, finish) = try await Self.connect(Counts())
        defer { Task { await finish() } }
        let follow = try await client.follow(simulators: Self.early)
        var states = follow.states.makeAsyncIterator()
        #expect(await states.next()?.sessionID == Self.early)
    }

    @Test func pushesForUnfollowedSessionsAreIgnoredAndRouteBySession() async throws {
        let (client, finish) = try await Self.connect(Counts())
        defer { Task { await finish() } }
        let first = try await client.follow(simulators: Self.session)
        let second = try await client.follow(simulators: Self.other)
        var firstStates = first.states.makeAsyncIterator()
        var secondStates = second.states.makeAsyncIterator()
        #expect(await firstStates.next() == Self.state(Self.session, .running))
        #expect(await secondStates.next() == Self.state(Self.other, .running))
        #expect(await client.simulatorFollowers[Self.nobody] == nil)
    }

    @Test func pushesWithNoReaderCoalesceToTheNewest() async throws {
        let (client, finish) = try await Self.connect(Counts())
        defer { Task { await finish() } }
        let burst = try await client.follow(simulators: Self.burst)
        // The peer handles requests in order: once this answer's state is in, the burst's three were routed.
        let marker = try await client.follow(simulators: Self.session)
        var markerStates = marker.states.makeAsyncIterator()
        _ = await markerStates.next()
        await client.unfollow(simulators: Self.burst, id: burst.id)
        var states = burst.states.makeAsyncIterator()
        #expect(await states.next() == Self.state(Self.burst, .running))
        #expect(await states.next() == nil)
    }

    @Test func aRefusedSubscribeThrowsAndLeavesNoFollower() async throws {
        let (client, finish) = try await Self.connect(Counts())
        defer { Task { await finish() } }
        await #expect(throws: ProtocolError(code: .notSubscribed, message: "join first")) {
            _ = try await client.follow(simulators: Self.refused)
        }
        #expect(await client.simulatorFollowers[Self.refused] == nil)
    }

    @Test func aRefusalFailsEveryFollowerWaitingOnThatSubscribe() async throws {
        let counts = Counts()
        let gate = AsyncStream.makeStream(of: Void.self)
        let (client, finish) = try await Self.connect(counts, gate: gate.stream)
        defer { Task { await finish() } }
        let first = Task { try await client.follow(simulators: Self.slowRefused) }
        await Self.waitFor { await client.simulatorFollowers[Self.slowRefused]?.streams.count == 1 }
        let second = Task { try await client.follow(simulators: Self.slowRefused) }
        await Self.waitFor { await client.simulatorFollowers[Self.slowRefused]?.streams.count == 2 }
        gate.continuation.yield()
        await #expect(throws: ProtocolError.self) { _ = try await first.value }
        await #expect(throws: ProtocolError.self) { _ = try await second.value }
        #expect(counts.subscribes.withLock { $0 } == 1)
        #expect(await client.simulatorFollowers[Self.slowRefused] == nil)
    }

    @Test func aFollowerCancelledDuringTheSubscribeIsDroppedAndUnsubscribes() async throws {
        let counts = Counts()
        let gate = AsyncStream.makeStream(of: Void.self)
        let (client, finish) = try await Self.connect(counts, gate: gate.stream)
        defer { Task { await finish() } }
        let pending = Task { try await client.follow(simulators: Self.slowAccepted) }
        await Self.waitFor { await client.simulatorFollowers[Self.slowAccepted] != nil }
        pending.cancel()
        gate.continuation.yield()
        await #expect(throws: CancellationError.self) { _ = try await pending.value }
        #expect(await client.simulatorFollowers[Self.slowAccepted] == nil)
        #expect(counts.unsubscribes.withLock { $0 } == 1)
    }

    @Test func aCancelledUnfollowStillUnsubscribes() async throws {
        let counts = Counts()
        let (client, finish) = try await Self.connect(counts)
        defer { Task { await finish() } }
        let follow = try await client.follow(simulators: Self.session)
        let leaving = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await client.unfollow(simulators: Self.session, id: follow.id)
        }
        await leaving.value
        #expect(counts.unsubscribes.withLock { $0 } == 1)
    }

    @Test func connectionLossFinishesEveryFollower() async throws {
        let (client, finish) = try await Self.connect(Counts())
        let follow = try await client.follow(simulators: Self.session)
        let other = try await client.follow(simulators: Self.other)
        var states = follow.states.makeAsyncIterator()
        var otherStates = other.states.makeAsyncIterator()
        _ = await states.next()
        _ = await otherStates.next()
        await finish()
        #expect(await states.next() == nil)
        #expect(await otherStates.next() == nil)
        #expect(await client.simulatorFollowers.isEmpty)
    }

    @Test func connectionLossDuringTheSubscribeFailsTheFollow() async throws {
        let gate = AsyncStream.makeStream(of: Void.self)
        let (client, finish) = try await Self.connect(Counts(), gate: gate.stream)
        let pending = Task { try await client.follow(simulators: Self.slowRefused) }
        await Self.waitFor { await client.simulatorFollowers[Self.slowRefused] != nil }
        await finish()
        gate.continuation.finish()
        await #expect(throws: (any Error).self) { _ = try await pending.value }
        #expect(await client.simulatorFollowers.isEmpty)
    }

    @Test func followingOnAClosedClientThrows() async throws {
        let (client, finish) = try await Self.connect(Counts())
        await finish()
        await #expect(throws: ClientError.self) { _ = try await client.follow(simulators: Self.session) }
        #expect(await client.simulatorFollowers.isEmpty)
    }
}
