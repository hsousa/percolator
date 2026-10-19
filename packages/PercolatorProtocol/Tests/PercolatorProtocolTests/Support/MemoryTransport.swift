import Foundation
import Synchronization
@testable import PercolatorProtocol

/// One end of an in-memory `FrameTransport` pair. Everything sent is recorded (`sent`) and passed through
/// `outgoing` before it reaches the peer, so tests can tamper with, drop or duplicate frames on the wire;
/// `inject` and `finishIncoming` act on this end's own incoming stream (replay, reorder, garbage, truncation).
final class MemoryTransport: FrameTransport, @unchecked Sendable {
    private struct State {
        var sent: [Frame] = []
        var outgoing: @Sendable (Int, Frame) -> [Frame] = { _, frame in [frame] }
        var sendError: (any Error)?
        var sentWaiters: [(count: Int, signal: AsyncStream<Void>.Continuation)] = []
        var startCount = 0
        var cancelled = false
    }

    let frames: AsyncThrowingStream<Frame, any Error>
    private let incoming: AsyncThrowingStream<Frame, any Error>.Continuation
    private let peer: AsyncThrowingStream<Frame, any Error>.Continuation
    private let state = Mutex(State())

    private init(
        frames: AsyncThrowingStream<Frame, any Error>,
        incoming: AsyncThrowingStream<Frame, any Error>.Continuation,
        peer: AsyncThrowingStream<Frame, any Error>.Continuation
    ) {
        self.frames = frames
        self.incoming = incoming
        self.peer = peer
    }

    static func pair() -> (MemoryTransport, MemoryTransport) {
        let (a, aContinuation) = AsyncThrowingStream.makeStream(of: Frame.self, throwing: (any Error).self)
        let (b, bContinuation) = AsyncThrowingStream.makeStream(of: Frame.self, throwing: (any Error).self)
        return (
            MemoryTransport(frames: a, incoming: aContinuation, peer: bContinuation),
            MemoryTransport(frames: b, incoming: bContinuation, peer: aContinuation)
        )
    }

    var sent: [Frame] { state.withLock { $0.sent } }
    var startCount: Int { state.withLock { $0.startCount } }
    var isCancelled: Bool { state.withLock { $0.cancelled } }

    /// Maps the n-th sent frame (0-based) to what the peer receives: `[]` drops it, two copies replay it.
    func setOutgoing(_ transform: @escaping @Sendable (Int, Frame) -> [Frame]) {
        state.withLock { $0.outgoing = transform }
    }

    /// Makes every later `send` throw `error` without writing anything.
    func failSends(with error: any Error) {
        state.withLock { $0.sendError = error }
    }

    /// Returns once at least `count` frames have been sent (or the waiting task is cancelled). Event-driven, no polling.
    func waitUntilSent(atLeast count: Int) async {
        let (signal, continuation) = AsyncStream.makeStream(of: Void.self)
        let ready = state.withLock { state -> Bool in
            if state.sent.count >= count { return true }
            state.sentWaiters.append((count, continuation))
            return false
        }
        if ready { return }
        for await _ in signal { return }
    }

    /// Delivers `frame` to this end as if the peer had sent it.
    func inject(_ frame: Frame) {
        incoming.yield(frame)
    }

    /// Ends this end's incoming stream, as if the peer closed (or the link failed with `error`).
    func finishIncoming(throwing error: (any Error)? = nil) {
        incoming.finish(throwing: error)
    }

    func start() async throws {
        state.withLock { $0.startCount += 1 }
    }

    func send(_ frame: Frame) async throws {
        let (delivered, signals) = try state.withLock { state -> ([Frame], [AsyncStream<Void>.Continuation]) in
            guard !state.cancelled else { throw CancellationError() }
            if let error = state.sendError { throw error }
            let delivered = state.outgoing(state.sent.count, frame)
            state.sent.append(frame)
            let count = state.sent.count
            let due = state.sentWaiters.filter { $0.count <= count }.map(\.signal)
            state.sentWaiters.removeAll { $0.count <= count }
            return (delivered, due)
        }
        for frame in delivered { peer.yield(frame) }
        for signal in signals {
            signal.yield()
            signal.finish()
        }
    }

    func cancel() {
        state.withLock { $0.cancelled = true }
        incoming.finish()
        peer.finish()
    }
}
