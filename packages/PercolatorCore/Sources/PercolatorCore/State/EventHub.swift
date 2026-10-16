import Foundation
import PercolatorProtocol
import Synchronization

/// Fans out state-change events to every connected client, stamping a monotonically increasing `seq`.
/// Synchronous so `StateStore` can publish inside the same actor turn as the change it describes.
public final class EventHub: Sendable {
    private struct State {
        var lastSeq: UInt64 = 0
        var subscribers: [UUID: AsyncStream<SequencedEvent>.Continuation] = [:]
    }

    private let state = Mutex(State())

    /// Events a subscriber may have queued before it is considered too slow and cut off.
    public static let defaultCapacity = 1024

    public init() {}

    /// Seq of the most recently published event (0 before any).
    public var lastSeq: UInt64 {
        state.withLock { $0.lastSeq }
    }

    var subscriberCount: Int {
        state.withLock { $0.subscribers.count }
    }

    public func subscribe(capacity: Int = EventHub.defaultCapacity) -> AsyncStream<SequencedEvent> {
        precondition(capacity > 0, "capacity must be positive")
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: SequencedEvent.self, bufferingPolicy: .bufferingOldest(capacity))
        continuation.onTermination = { [weak self] _ in
            self?.unsubscribe(id)
        }
        state.withLock { $0.subscribers[id] = continuation }
        return stream
    }

    /// State-bearing events must only be published from inside a `StateStore` actor turn,
    /// or the Welcome watermark invariant (snapshot reflects exactly seq <= lastSeq) breaks.
    @discardableResult
    func publish(_ event: Event) -> SequencedEvent {
        // Yield under the lock so concurrent publishers can't deliver out of seq order.
        let (sequenced, overflowed) = state.withLock { state in
            state.lastSeq += 1
            let sequenced = SequencedEvent(seq: state.lastSeq, event: event)
            var overflowed: [AsyncStream<SequencedEvent>.Continuation] = []
            for (id, continuation) in state.subscribers {
                if case .dropped = continuation.yield(sequenced) {
                    state.subscribers[id] = nil
                    overflowed.append(continuation)
                }
            }
            return (sequenced, overflowed)
        }
        // Outside the lock: finishing runs onTermination, which takes the lock.
        // The client sees its stream end, gets disconnected, and resyncs on reconnect.
        for continuation in overflowed {
            continuation.finish()
        }
        return sequenced
    }

    /// Runs inside `onTermination`, which can fire while `publish` holds the lock and is itself waiting on that
    /// same continuation (yield vs. termination). Blocking here would deadlock, so when the lock is busy
    /// the removal moves off this thread and waits there instead.
    private func unsubscribe(_ id: UUID) {
        let removed: Void? = state.withLockIfAvailable { _ = $0.subscribers.removeValue(forKey: id) }
        if removed == nil {
            DispatchQueue.global().async { [weak self] in
                _ = self?.state.withLock { $0.subscribers.removeValue(forKey: id) }
            }
        }
    }
}
