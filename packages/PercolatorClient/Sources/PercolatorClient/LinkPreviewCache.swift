import Foundation
import PercolatorProtocol

/// Main-actor cache over a `link.preview` fetch, one per host, so re-opening a card costs no round trip. Keyed by the
/// request URL's `absoluteString`.
@MainActor public final class LinkPreviewCache {
    public enum Outcome: Equatable, Sendable {
        case preview(LinkPreview)
        case unavailable
    }

    private struct Entry {
        var outcome: Outcome
        var expires: Date
        var order: Int
    }

    private let capacity: Int
    private let successTTL: TimeInterval
    private let failureTTL: TimeInterval
    private let now: @MainActor () -> Date
    private let fetch: @MainActor (URL) async throws -> LinkPreview
    private var entries: [String: Entry] = [:]
    /// Waiters per key of the fetch in flight.
    private var inFlight: [String: [Int: AsyncStream<Outcome>.Continuation]] = [:]
    private var counter = 0

    public init(
        capacity: Int = 128, successTTL: Duration = .seconds(300), failureTTL: Duration = .seconds(60),
        now: @escaping @MainActor () -> Date = Date.init,
        fetch: @escaping @MainActor (URL) async throws -> LinkPreview
    ) {
        self.capacity = max(1, capacity)
        self.successTTL = successTTL.timeInterval
        self.failureTTL = failureTTL.timeInterval
        self.now = now
        self.fetch = fetch
    }

    /// Cached outcome when fresh, else shares an in-flight fetch, else fetches. A `ProtocolError` of any code → `.unavailable`,
    /// cached for `failureTTL`; any other error (transport failure) → `.unavailable`, not cached; cancellation of the caller → returns `.unavailable`
    /// without caching (the shared fetch continues for other waiters).
    public func outcome(for url: URL) async -> Outcome {
        if let hit = cached(url) { return hit }
        let key = url.absoluteString
        if inFlight[key] == nil {
            inFlight[key] = [:]
            // Runs only once the caller suspends below, after it registered as a waiter.
            Task { @MainActor [fetch] in
                let result: Outcome
                var cacheable = true
                do {
                    result = .preview(try await fetch(url))
                } catch {
                    result = .unavailable
                    // A transport failure (brief disconnect) must not poison the link for the failure TTL.
                    cacheable = error is ProtocolError
                }
                finish(key, result, cacheable: cacheable)
            }
        }
        counter += 1
        let id = counter
        let (stream, continuation) = AsyncStream<Outcome>.makeStream()
        inFlight[key]?[id] = continuation
        for await outcome in stream { return outcome }
        // The stream ended without an answer: the caller was cancelled.
        inFlight[key]?[id] = nil
        return .unavailable
    }

    /// Fresh cached outcome without fetching (for instant re-opening of a card).
    public func cached(_ url: URL) -> Outcome? {
        let key = url.absoluteString
        guard let entry = entries[key] else { return nil }
        guard now() < entry.expires else {
            entries[key] = nil
            return nil
        }
        return entry.outcome
    }

    private func finish(_ key: String, _ outcome: Outcome, cacheable: Bool) {
        counter += 1
        if cacheable {
            let ttl: TimeInterval
            if case .preview = outcome { ttl = successTTL } else { ttl = failureTTL }
            entries[key] = Entry(outcome: outcome, expires: now().addingTimeInterval(ttl), order: counter)
            if entries.count > capacity {
                let date = now()
                entries = entries.filter { $0.value.expires > date }
            }
            while entries.count > capacity, let oldest = entries.min(by: { $0.value.order < $1.value.order })?.key {
                entries[oldest] = nil
            }
        }
        guard let waiters = inFlight.removeValue(forKey: key) else { return }
        for continuation in waiters.values {
            continuation.yield(outcome)
            continuation.finish()
        }
    }
}

private extension Duration {
    var timeInterval: TimeInterval {
        let parts = components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}
