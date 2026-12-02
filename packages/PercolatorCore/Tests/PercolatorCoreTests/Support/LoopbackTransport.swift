import Foundation
import Synchronization
import PercolatorProtocol

/// An in-memory `FrameTransport`: what one end sends arrives on the other end's `frames`.
final class LoopbackTransport: FrameTransport, Sendable {
    private struct State {
        var started = 0
        var cancelled = 0
        /// Every `tolerateSilence` call, in order.
        var tolerated: [Bool] = []
        var peer: LoopbackTransport?
        /// `holdSends()`: sends wait here, as on a socket whose peer stopped reading, until `cancel()` fails them.
        var holding = false
        var nextHeld = 0
        var held: [Int: CheckedContinuation<Void, any Error>] = [:]
        /// Held sends whose task was cancelled before they registered.
        var cancelledHeld: Set<Int> = []
    }

    let frames: AsyncThrowingStream<Frame, any Error>
    private let continuation: AsyncThrowingStream<Frame, any Error>.Continuation
    private let state = Mutex(State())

    private init() {
        (frames, continuation) = AsyncThrowingStream.makeStream(of: Frame.self)
    }

    static func pair() -> (LoopbackTransport, LoopbackTransport) {
        let a = LoopbackTransport()
        let b = LoopbackTransport()
        a.state.withLock { $0.peer = b }
        b.state.withLock { $0.peer = a }
        return (a, b)
    }

    var startCount: Int { state.withLock { $0.started } }
    /// Whether silence is tolerated now (the last `tolerateSilence`; false before any).
    var toleratesSilence: Bool { state.withLock { $0.tolerated.last ?? false } }

    func tolerateSilence(_ tolerated: Bool) { state.withLock { $0.tolerated.append(tolerated) } }
    var cancelCount: Int { state.withLock { $0.cancelled } }

    func start() async throws { state.withLock { $0.started += 1 } }

    /// From now on sends never complete (the peer stopped reading) until `cancel()`, which fails them.
    func holdSends() { state.withLock { $0.holding = true } }

    var heldSendCount: Int { state.withLock { $0.held.count } }

    func send(_ frame: Frame) async throws {
        if state.withLock({ $0.holding }) { try await waitHeld() }
        // Throwing once the peer is gone is intentional: it mimics a real transport's send after teardown.
        guard let peer = state.withLock({ $0.peer }) else { throw CancellationError() }
        peer.continuation.yield(frame)
    }

    private func waitHeld() async throws {
        let id = state.withLock { state -> Int in
            state.nextHeld += 1
            return state.nextHeld
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (held: CheckedContinuation<Void, any Error>) in
                let gone = state.withLock { state -> Bool in
                    if state.cancelledHeld.remove(id) != nil || state.peer == nil { return true }
                    state.held[id] = held
                    return false
                }
                if gone { held.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let held = state.withLock { state -> CheckedContinuation<Void, any Error>? in
                guard let held = state.held.removeValue(forKey: id) else {
                    // Cancelled before registering: the registration sees the marker.
                    state.cancelledHeld.insert(id)
                    return nil
                }
                return held
            }
            held?.resume(throwing: CancellationError())
        }
    }

    func cancel() {
        let (peer, held) = state.withLock { state -> (LoopbackTransport?, [CheckedContinuation<Void, any Error>]) in
            state.cancelled += 1
            defer { state.peer = nil; state.held = [:] }
            return (state.peer, Array(state.held.values))
        }
        continuation.finish()
        peer?.continuation.finish()
        for send in held { send.resume(throwing: CancellationError()) }
    }
}
