import Foundation
import PercolatorProtocol

/// One local follower of a session's `simulator` state pushes.
public struct SimulatorStateFollow: Sendable {
    public let id: UUID
    /// `bufferingNewest(1)` (each state is a full replacement); the latest known state first when one is cached.
    public let states: AsyncStream<SimulatorState>

    /// Public for other modules' scripted sources (the Mac app's tests).
    public init(id: UUID, states: AsyncStream<SimulatorState>) {
        self.id = id
        self.states = states
    }
}

/// What `SimulatorSession`/`SimulatorStream` need from a connection. `DaemonClient` is the real one; tests script their own.
/// A class: one instance = one connection (input numbering and stale-attach checks compare identity).
public protocol SimulatorSource: AnyObject, Sendable {
    /// Registered before `simulator.subscribe`; the first follower of a session sends it, later ones share it (and get
    /// the cached latest state at once). Throws the daemon's refusal (`notSubscribed`, `simulatorUnavailable`, …).
    func follow(simulators session: SessionID) async throws -> SimulatorStateFollow
    /// Ends that follower's stream; the last one of the session sends `simulator.unsubscribe` (errors ignored).
    func unfollow(simulators session: SessionID, id: UUID) async
    func request(_ request: Request) async throws -> Response
    func openSimulatorLane(
        streamID: UInt32, sink: any SimulatorFrameSink, maxLongSide: UInt16, codecPrefs: [SimulatorCodec],
        clock: @escaping @Sendable () -> UInt64, restartOnDecodeFailure: Bool
    ) async -> SimulatorLane
    func closeSimulatorLane(_ lane: SimulatorLane) async
}

/// The local followers of one session's state (`DaemonClient.simulatorFollowers`).
struct SimulatorFollowers {
    var streams: [UUID: AsyncStream<SimulatorState>.Continuation] = [:]
    var latest: SimulatorState?
    /// The session's one `simulator.subscribe`, shared by every follower that arrived while it was in flight.
    var subscribing: Task<Void, any Error>?
}

extension DaemonClient: SimulatorSource {
    /// The daemon replaces a connection's subscription per session, so every local follower of `session` shares one
    /// `simulator.subscribe`: two followers each subscribing would end each other's pushes.
    public func follow(simulators session: SessionID) async throws -> SimulatorStateFollow {
        if isClosed { throw ClientError.connectionClosed }
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: SimulatorState.self, bufferingPolicy: .bufferingNewest(1))
        // Registered before the request, so a push racing the answer isn't lost.
        var followers = simulatorFollowers[session] ?? SimulatorFollowers()
        followers.streams[id] = continuation
        if let latest = followers.latest { continuation.yield(latest) }
        // The daemon keeps one subscription per (connection, session): a subscribe overtaking the last follower's
        // unsubscribe would be dropped by it, so it waits for that unsubscribe first.
        let unsubscribing = simulatorUnsubscribes[session]
        let subscribing = followers.subscribing ?? Task {
            await unsubscribing?.value
            try await self.expectAccepted(.simulatorSubscribe(SessionTarget(sessionID: session)))
        }
        followers.subscribing = subscribing
        simulatorFollowers[session] = followers
        do {
            try await subscribing.value
        } catch {
            // Refused: every follower that waited on this subscribe fails with it.
            if let failed = simulatorFollowers[session], failed.subscribing == subscribing {
                simulatorFollowers[session] = nil
                for stream in failed.streams.values { stream.finish() }
            }
            continuation.finish()
            throw error
        }
        // A caller cancelled while the shared subscribe ran never learns its id: drop the follower (the last one
        // unsubscribes) so it can't hold the subscription for good.
        if Task.isCancelled {
            await unfollow(simulators: session, id: id)
            throw CancellationError()
        }
        return SimulatorStateFollow(id: id, states: stream)
    }

    public func unfollow(simulators session: SessionID, id: UUID) async {
        guard var followers = simulatorFollowers[session], let stream = followers.streams.removeValue(forKey: id) else { return }
        stream.finish()
        guard followers.streams.isEmpty else {
            simulatorFollowers[session] = followers
            return
        }
        simulatorFollowers[session] = nil
        // Unstructured: a request from a cancelled task is refused, and a cancelled caller must still unsubscribe.
        // After the session's subscribe (it may still be in flight), so the daemon sees them in order.
        let subscribing = followers.subscribing
        let unsubscribing = Task {
            _ = try? await subscribing?.value
            try? await self.expectAccepted(.simulatorUnsubscribe(SessionTarget(sessionID: session)))
        }
        simulatorUnsubscribes[session] = unsubscribing
        // Awaited like any request: a cancelled caller can't cut short a daemon that never answers.
        await unsubscribing.value
        if simulatorUnsubscribes[session] == unsubscribing { simulatorUnsubscribes[session] = nil }
    }

    /// Caches the newest state and yields it to the session's followers; pushes for a session nobody follows are ignored.
    func deliverSimulator(_ state: SimulatorState) {
        guard var followers = simulatorFollowers[state.sessionID] else { return }
        followers.latest = state
        simulatorFollowers[state.sessionID] = followers
        for stream in followers.streams.values { stream.yield(state) }
    }

    /// Connection teardown: every follower's stream ends (sessions follow again on the next link).
    func finishSimulatorFollowers() {
        let all = simulatorFollowers.values
        simulatorFollowers.removeAll()
        simulatorUnsubscribes.removeAll()
        for followers in all {
            for stream in followers.streams.values { stream.finish() }
        }
    }
}
