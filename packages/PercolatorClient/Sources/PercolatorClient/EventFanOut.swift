import Foundation

/// A one-shot event handed to every stream made from it (`layout.revealed`, `disk.lowSpace`): a stream sees only events
/// yielded while it is iterated (newest `buffer` kept), nothing is replayed; one is dropped when its consumer stops.
@MainActor
final class EventFanOut<Element: Sendable> {
    private var continuations: [UUID: AsyncStream<Element>.Continuation] = [:]
    private let buffer: Int

    init(buffer: Int) {
        self.buffer = buffer
    }

    func stream() -> AsyncStream<Element> {
        let (stream, continuation) = AsyncStream.makeStream(of: Element.self, bufferingPolicy: .bufferingNewest(buffer))
        let id = UUID()
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.continuations[id] = nil }
        }
        return stream
    }

    func yield(_ element: Element) {
        for continuation in continuations.values { continuation.yield(element) }
    }

    /// Test seam: live streams.
    var count: Int { continuations.count }
}
