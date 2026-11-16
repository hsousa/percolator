import Foundation
import PercolatorProtocol
import Synchronization

/// Fans out state-change events to every connected client, stamping a monotonically increasing `seq`.
/// Synchronous so `StateStore` can publish inside the same actor turn as the change it describes.
public final class EventHub: Sendable {
    private struct State {
        var lastSeq: UInt64 = 0
        var subscribers: [UUID: HubSubscriber<SequencedEvent>] = [:]
        /// Connections' forwarding loops (`subscribeShared`): one `SharedEvent` per event for all of them.
        var sharedSubscribers: [UUID: HubSubscriber<SharedEvent>] = [:]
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
            state.sharedSubscribers = state.sharedSubscribers.filter { !$0.value.isEnded }
            return state.subscribers.count + state.sharedSubscribers.count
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

    /// For a connection's forwarding loop (#630): the same events as `subscribe`, each as one `SharedEvent` every such
    /// subscriber shares, so its frame is encoded once per form however many connections send it.
    public func subscribeShared(capacity: Int = EventHub.defaultCapacity) -> AsyncStream<SharedEvent> {
        precondition(capacity > 0, "capacity must be positive")
        let (subscriber, stream) = HubSubscriber<SharedEvent>.make(capacity: capacity)
        state.withLock { state in
            state.sharedSubscribers = state.sharedSubscribers.filter { !$0.value.isEnded }
            state.sharedSubscribers[UUID()] = subscriber
        }
        return stream
    }

    /// State-bearing events must only be published from inside a `StateStore` actor turn,
    /// or the Welcome watermark invariant (snapshot reflects exactly seq <= lastSeq) breaks.
    @discardableResult
    func publish(_ event: Event) -> SequencedEvent {
        // Yield under the lock so concurrent publishers can't deliver out of seq order.
        let (sequenced, overflowed, sharedOverflowed) = state.withLock { state in
            state.lastSeq += 1
            let sequenced = SequencedEvent(seq: state.lastSeq, event: event)
            let overflowed = Self.deliver(sequenced, to: &state.subscribers)
            let shared = state.sharedSubscribers.isEmpty ? [] : Self.deliver(SharedEvent(sequenced), to: &state.sharedSubscribers)
            return (sequenced, overflowed, shared)
        }
        // The client sees its stream end, gets disconnected, and resyncs on reconnect.
        for subscriber in overflowed {
            subscriber.continuation.finish()
        }
        for subscriber in sharedOverflowed {
            subscriber.continuation.finish()
        }
        return sequenced
    }

    /// Yields `element` to each subscriber, dropping ended and overflowed ones; returns the overflowed (to finish outside
    /// the lock).
    private static func deliver<Element>(
        _ element: Element, to subscribers: inout [UUID: HubSubscriber<Element>]
    ) -> [HubSubscriber<Element>] {
        var overflowed: [HubSubscriber<Element>] = []
        for (id, subscriber) in subscribers {
            switch subscriber.deliver(element) {
            case .delivered: break
            case .ended: subscribers[id] = nil
            case .overflowed:
                subscribers[id] = nil
                overflowed.append(subscriber)
            }
        }
        return overflowed
    }
}
