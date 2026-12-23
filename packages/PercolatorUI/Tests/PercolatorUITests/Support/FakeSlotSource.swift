import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization

/// A scripted `SlotSource` for the app's tests: every follow answers `initial` and a stream the test pushes into with
/// `push`; prioritize/cancel are recorded and throw `failure` when set.
final class FakeSlotSource: SlotSource, Sendable {
    private struct State {
        var continuation: AsyncStream<SlotSnapshot>.Continuation?
        var follows = 0
        var prioritized: [SessionID] = []
        var cancelled: [String] = []
        var shutDown: [String] = []
        var kept: [String] = []
        var failure: ProtocolError?
        var shutdownGate: AsyncStream<Void>?
    }

    private let initial: SlotSnapshot
    private let state = Mutex(State())

    init(initial: SlotSnapshot = .empty) { self.initial = initial }

    var follows: Int { state.withLock { $0.follows } }
    var prioritized: [SessionID] { state.withLock { $0.prioritized } }
    var cancelled: [String] { state.withLock { $0.cancelled } }
    var shutDown: [String] { state.withLock { $0.shutDown } }
    /// `<udid> <minutes, or "default">`.
    var kept: [String] { state.withLock { $0.kept } }

    func fail(with error: ProtocolError) { state.withLock { $0.failure = error } }

    /// Shutdowns are not answered until `gate` finishes.
    func holdShutdowns(until gate: AsyncStream<Void>) { state.withLock { $0.shutdownGate = gate } }

    func push(_ snapshot: SlotSnapshot) {
        _ = state.withLock { $0.continuation }?.yield(snapshot)
    }

    func followSlots() async throws -> (snapshot: SlotSnapshot, events: AsyncStream<SlotSnapshot>) {
        let (stream, continuation) = AsyncStream.makeStream(of: SlotSnapshot.self)
        state.withLock {
            $0.continuation?.finish()
            $0.continuation = continuation
            $0.follows += 1
        }
        return (initial, stream)
    }

    func unfollowSlots() async throws {
        state.withLock { $0.continuation?.finish() }
    }

    func prioritizeSlot(session: SessionID, minutes: Int?) async throws {
        let failure = state.withLock { state -> ProtocolError? in
            state.prioritized.append(session)
            return state.failure
        }
        if let failure { throw failure }
    }

    func cancelSlot(job: String) async throws {
        let failure = state.withLock { state -> ProtocolError? in
            state.cancelled.append(job)
            return state.failure
        }
        if let failure { throw failure }
    }

    func shutdownSlotSimulator(udid: String) async throws {
        let failure = state.withLock { state -> ProtocolError? in
            state.shutDown.append(udid)
            return state.failure
        }
        if let gate = state.withLock({ $0.shutdownGate }) { for await _ in gate {} }
        if let failure { throw failure }
    }

    func keepSlotSimulator(udid: String, minutes: Int?) async throws {
        let failure = state.withLock { state -> ProtocolError? in
            state.kept.append("\(udid) \(minutes.map(String.init) ?? "default")")
            return state.failure
        }
        if let failure { throw failure }
    }
}
