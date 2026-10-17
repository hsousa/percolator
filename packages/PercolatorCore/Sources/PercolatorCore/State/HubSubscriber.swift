import Synchronization

/// One hub subscriber: its stream's continuation plus an ended flag that the stream's `onTermination` sets.
///
/// Hubs yield under their lock, and `onTermination` can run inside such a yield (the consumer goes away mid-publish),
/// so the handler must never take the hub lock. It only sets the flag; the hub drops ended subscribers the next time it
/// holds its lock (publish, subscribe, count), and drops any whose yield reports `.terminated`.
final class HubSubscriber<Element: Sendable>: Sendable {
    enum Delivery: Equatable {
        case delivered
        /// The consumer is gone; forget the subscriber.
        case ended
        /// The consumer fell more than its buffer behind; forget it and finish its stream outside the lock.
        case overflowed
    }

    let continuation: AsyncStream<Element>.Continuation
    private let ended = Atomic<Bool>(false)

    init(_ continuation: AsyncStream<Element>.Continuation) {
        self.continuation = continuation
    }

    var isEnded: Bool { ended.load(ordering: .acquiring) }

    /// Called from `onTermination`; touches nothing but the flag.
    func markEnded() { ended.store(true, ordering: .releasing) }

    func deliver(_ element: Element) -> Delivery {
        if isEnded { return .ended }
        switch continuation.yield(element) {
        case .enqueued: return .delivered
        case .dropped: return .overflowed
        case .terminated: return .ended
        @unknown default: return .ended
        }
    }

    /// A subscriber whose `onTermination` marks it ended. The stream buffers at most `capacity` elements.
    static func make(capacity: Int) -> (subscriber: HubSubscriber<Element>, stream: AsyncStream<Element>) {
        let (stream, continuation) = AsyncStream.makeStream(of: Element.self, bufferingPolicy: .bufferingOldest(capacity))
        let subscriber = HubSubscriber(continuation)
        continuation.onTermination = { [weak subscriber] _ in subscriber?.markEnded() }
        return (subscriber, stream)
    }
}
