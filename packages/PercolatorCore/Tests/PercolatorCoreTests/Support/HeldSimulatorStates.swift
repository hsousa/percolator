import Foundation
import PercolatorProtocol
@testable import PercolatorCore

/// A `SimulatorStateSubscribing` the test drives, like `HeldPorts`: each subscription's state is `initial[session]` (else
/// empty); `push` yields to that session's live streams; records every `unsubscribe(id)`.
actor HeldSimulatorStates: SimulatorStateSubscribing {
    private(set) var subscribeCount = 0
    private(set) var handedOut: [UUID] = []
    private(set) var unsubscribed: [UUID] = []
    private var feeds: [UUID: (session: SessionID, continuation: AsyncStream<SimulatorState>.Continuation)] = [:]
    private var initial: [SessionID: SimulatorState] = [:]

    func setInitial(_ state: SimulatorState, for session: SessionID) { initial[session] = state }

    func push(_ state: SimulatorState) {
        for feed in feeds.values where feed.session == state.sessionID { feed.continuation.yield(state) }
    }

    func subscribe(_ session: SessionID) async -> SimulatorStateSubscription {
        subscribeCount += 1
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: SimulatorState.self, bufferingPolicy: .bufferingNewest(16))
        feeds[id] = (session, continuation)
        handedOut.append(id)
        let state = initial[session] ?? SimulatorState(sessionID: session, devices: [], attached: [])
        return SimulatorStateSubscription(id: id, state: state, events: stream)
    }

    func unsubscribe(_ id: UUID) {
        unsubscribed.append(id)
        feeds.removeValue(forKey: id)?.continuation.finish()
    }
}

/// Polls `condition` until it holds or `timeout` passes (bounded).
func simulatorStatesEventually(timeout: Duration = .seconds(5), _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        do { try await Task.sleep(for: .milliseconds(20)) } catch { break }
    }
    return await condition()
}
