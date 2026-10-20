import Foundation
import Synchronization
import PercolatorProtocol

/// An in-memory `FrameTransport`: what one end sends arrives on the other end's `frames`. Cancelling either end
/// ends both streams. (A small copy of Core's test double; Client tests can't see Core's.)
final class LoopbackTransport: FrameTransport, Sendable {
    private struct State {
        var cancelled = 0
        var peer: LoopbackTransport?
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

    var cancelCount: Int { state.withLock { $0.cancelled } }

    func start() async throws {}

    func send(_ frame: Frame) async throws {
        guard let peer = state.withLock({ $0.peer }) else { throw CancellationError() }
        peer.continuation.yield(frame)
    }

    func cancel() {
        let peer = state.withLock { state -> LoopbackTransport? in
            state.cancelled += 1
            defer { state.peer = nil }
            return state.peer
        }
        continuation.finish()
        peer?.continuation.finish()
    }
}
