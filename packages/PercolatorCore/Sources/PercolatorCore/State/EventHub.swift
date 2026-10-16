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

    public init() {}

    /// Seq of the most recently published event (0 before any).
    public var lastSeq: UInt64 {
        state.withLock { $0.lastSeq }
    }

    var subscriberCount: Int {
        state.withLock { $0.subscribers.count }
    }

    public func subscribe() -> AsyncStream<SequencedEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: SequencedEvent.self)
        continuation.onTermination = { [weak self] _ in
            self?.unsubscribe(id)
        }
        state.withLock { $0.subscribers[id] = continuation }
        return stream
    }

    @discardableResult
    public func publish(_ event: Event) -> SequencedEvent {
        // Yield under the lock so concurrent publishers can't deliver out of seq order.
        state.withLock { state in
            state.lastSeq += 1
            let sequenced = SequencedEvent(seq: state.lastSeq, event: event)
            for continuation in state.subscribers.values {
                continuation.yield(sequenced)
            }
            return sequenced
        }
    }

    private func unsubscribe(_ id: UUID) {
        _ = state.withLock { $0.subscribers.removeValue(forKey: id) }
    }
}
