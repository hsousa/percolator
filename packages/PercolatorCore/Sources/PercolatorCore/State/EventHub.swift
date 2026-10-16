import Foundation
import PercolatorProtocol

/// Fans out state-change events to every connected client, stamping a monotonically increasing `seq`.
public actor EventHub {
    private var nextSeq: UInt64 = 1
    private var subscribers: [UUID: AsyncStream<SequencedEvent>.Continuation] = [:]

    public init() {}

    public func subscribe() -> AsyncStream<SequencedEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: SequencedEvent.self)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        subscribers[id] = continuation
        return stream
    }

    public func publish(_ event: Event) {
        let sequenced = SequencedEvent(seq: nextSeq, event: event)
        nextSeq += 1
        for continuation in subscribers.values {
            continuation.yield(sequenced)
        }
    }

    private func unsubscribe(_ id: UUID) {
        subscribers[id] = nil
    }
}
