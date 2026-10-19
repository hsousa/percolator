import Foundation
import PercolatorProtocol
import Synchronization

/// Fans out state-change events to every connected client, stamping a monotonically increasing `seq`.
/// Synchronous so `StateStore` can publish inside the same actor turn as the change it describes.
public final class EventHub: Sendable {
    private struct State {
        var lastSeq: UInt64 = 0
        var subscribers: [UUID: HubSubscriber<SequencedEvent>] = [:]
    }

    private let state = Mutex(State())

    /// Events a subscriber may have queued before it is considered too slow and cut off.
    public static let defaultCapacity = 1024

    /// Identifies this hub, hence one run of the daemon: `lastSeq` restarts at 0 with every new hub, so clients pair
    /// a remembered seq with this epoch before trusting it.
    public let epoch = UUID().uuidString

    public init() {}

    /// Seq of the most recently published event (0 before any).
    public var lastSeq: UInt64 {
        state.withLock { $0.lastSeq }
    }

    var subscriberCount: Int {
        state.withLock { state in
            state.subscribers = state.subscribers.filter { !$0.value.isEnded }
            return state.subscribers.count
        }
    }

    public func subscribe(capacity: Int = EventHub.defaultCapacity) -> AsyncStream<SequencedEvent> {
        precondition(capacity > 0, "capacity must be positive")
        let (subscriber, stream) = HubSubscriber<SequencedEvent>.make(capacity: capacity)
        state.withLock { state in
            state.subscribers = state.subscribers.filter { !$0.value.isEnded }
            state.subscribers[UUID()] = subscriber
        }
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
            var overflowed: [HubSubscriber<SequencedEvent>] = []
            for (id, subscriber) in state.subscribers {
                switch subscriber.deliver(sequenced) {
                case .delivered: break
                case .ended: state.subscribers[id] = nil
                case .overflowed:
                    state.subscribers[id] = nil
                    overflowed.append(subscriber)
                }
            }
            return (sequenced, overflowed)
        }
        // The client sees its stream end, gets disconnected, and resyncs on reconnect.
        for subscriber in overflowed {
            subscriber.continuation.finish()
        }
        return sequenced
    }
}
