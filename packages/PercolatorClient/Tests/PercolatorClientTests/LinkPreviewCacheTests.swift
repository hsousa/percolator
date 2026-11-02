import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// A fetch the test answers by hand: each call parks until `finish(_:with:)`.
@MainActor private final class GatedFetch {
    private(set) var calls: [String] = []
    private var parked: [(url: String, continuation: CheckedContinuation<LinkPreview, any Error>)] = []

    func fetch(_ url: URL) async throws -> LinkPreview {
        calls.append(url.absoluteString)
        return try await withCheckedThrowingContinuation { parked.append((url.absoluteString, $0)) }
    }

    func finish(_ url: String, with result: Result<LinkPreview, any Error>) {
        guard let index = parked.firstIndex(where: { $0.url == url }) else { return }
        parked.remove(at: index).continuation.resume(with: result)
    }
}

@MainActor private final class PreviewTestClock {
    var date = Date(timeIntervalSince1970: 1_000_000)
    func advance(_ seconds: TimeInterval) { date.addTimeInterval(seconds) }
}

@MainActor private final class PreviewCallCounter { var count = 0 }

@MainActor @Suite(.timeLimit(.minutes(1))) struct LinkPreviewCacheTests {
    private let clock = PreviewTestClock()

    private func preview(_ url: String) -> LinkPreview {
        LinkPreview(url: url, kind: .generic, title: "T", fetchedAt: Date(timeIntervalSince1970: 0))
    }

    private func url(_ string: String) -> URL { URL(string: string)! }

    /// A cache over an immediate fetch that counts calls and answers `answer`.
    private func makeCache(
        capacity: Int = 128, counter: PreviewCallCounter = PreviewCallCounter(), answer: @escaping @MainActor (URL) throws -> LinkPreview
    ) -> LinkPreviewCache {
        LinkPreviewCache(capacity: capacity, now: { [clock] in clock.date }, fetch: { url in
            counter.count += 1
            return try answer(url)
        })
    }

    private func gatedCache(_ gate: GatedFetch) -> LinkPreviewCache {
        LinkPreviewCache(now: { [clock] in clock.date }, fetch: { try await gate.fetch($0) })
    }

    @Test func aFreshHitDoesNotFetchAgain() async {
        let counter = PreviewCallCounter()
        let cache = makeCache(counter: counter) { [self] in preview($0.absoluteString) }
        let first = await cache.outcome(for: url("https://x.com/a"))
        clock.advance(299)
        let second = await cache.outcome(for: url("https://x.com/a"))
        #expect(first == .preview(preview("https://x.com/a")))
        #expect(second == first)
        #expect(counter.count == 1)
    }

    @Test func aSuccessExpiresAfterFiveMinutes() async {
        let counter = PreviewCallCounter()
        let cache = makeCache(counter: counter) { [self] in preview($0.absoluteString) }
        _ = await cache.outcome(for: url("https://x.com/a"))
        clock.advance(300)
        #expect(cache.cached(url("https://x.com/a")) == nil)
        _ = await cache.outcome(for: url("https://x.com/a"))
        #expect(counter.count == 2)
    }

    @Test func aFailureIsCachedForSixtySecondsThenRetried() async {
        let counter = PreviewCallCounter()
        let cache = makeCache(counter: counter) { _ in throw ProtocolError(code: .previewUnavailable, message: "no") }
        #expect(await cache.outcome(for: url("https://x.com/a")) == .unavailable)
        clock.advance(59)
        #expect(await cache.outcome(for: url("https://x.com/a")) == .unavailable)
        #expect(counter.count == 1)
        clock.advance(1)
        #expect(await cache.outcome(for: url("https://x.com/a")) == .unavailable)
        #expect(counter.count == 2)
    }

    @Test func aTransportErrorIsUnavailableButNotCached() async {
        let counter = PreviewCallCounter()
        let transport = makeCache(counter: counter) { [self] _ in
            if counter.count == 1 { throw ClientError.connectionClosed }
            return preview("https://x.com/a")
        }
        #expect(await transport.outcome(for: url("https://x.com/a")) == .unavailable)
        #expect(transport.cached(url("https://x.com/a")) == nil)
        #expect(await transport.outcome(for: url("https://x.com/a")) == .preview(preview("https://x.com/a")))
        #expect(counter.count == 2)
    }

    @Test func anyProtocolCodeIsUnavailable() async {
        let other = makeCache { _ in throw ProtocolError(code: .internalError, message: "boom") }
        #expect(await other.outcome(for: url("https://x.com/a")) == .unavailable)
    }

    @Test func concurrentOutcomesShareOneFetch() async {
        let gate = GatedFetch()
        let cache = gatedCache(gate)
        let target = url("https://x.com/a")
        let first = Task { @MainActor in await cache.outcome(for: target) }
        let second = Task { @MainActor in await cache.outcome(for: target) }
        await yieldUntil { gate.calls.count >= 1 }
        gate.finish("https://x.com/a", with: .success(preview("https://x.com/a")))
        let results = await [first.value, second.value]
        #expect(results == [.preview(preview("https://x.com/a")), .preview(preview("https://x.com/a"))])
        #expect(gate.calls == ["https://x.com/a"])
    }

    @Test func theOldestEntryIsEvictedAtCapacity() async {
        let cache = makeCache(capacity: 2) { [self] in preview($0.absoluteString) }
        for name in ["a", "b", "c"] { _ = await cache.outcome(for: url("https://x.com/\(name)")) }
        #expect(cache.cached(url("https://x.com/a")) == nil)
        #expect(cache.cached(url("https://x.com/b")) != nil)
        #expect(cache.cached(url("https://x.com/c")) != nil)
    }

    @Test func cachedIsNilBeforeAndSetAfter() async {
        let cache = makeCache { [self] in preview($0.absoluteString) }
        #expect(cache.cached(url("https://x.com/a")) == nil)
        _ = await cache.outcome(for: url("https://x.com/a"))
        #expect(cache.cached(url("https://x.com/a")) == .preview(preview("https://x.com/a")))
    }

    @Test func cancellingOneWaiterLeavesTheOtherItsPreview() async {
        let gate = GatedFetch()
        let cache = gatedCache(gate)
        let target = url("https://x.com/a")
        let first = Task { @MainActor in await cache.outcome(for: target) }
        let second = Task { @MainActor in await cache.outcome(for: target) }
        await yieldUntil { gate.calls.count == 1 }
        await Task.yield()
        first.cancel()
        #expect(await first.value == .unavailable)
        gate.finish("https://x.com/a", with: .success(preview("https://x.com/a")))
        #expect(await second.value == .preview(preview("https://x.com/a")))
        #expect(gate.calls.count == 1)
        #expect(cache.cached(target) == .preview(preview("https://x.com/a")))
    }

    @Test func insertingAtCapacityDropsExpiredEntriesBeforeTheOldestLive() async {
        let cache = makeCache(capacity: 2) { [self] url in
            if url.lastPathComponent == "b" { throw ProtocolError(code: .previewUnavailable, message: "no") }
            return preview(url.absoluteString)
        }
        _ = await cache.outcome(for: url("https://x.com/a")) // live 300 s, oldest
        _ = await cache.outcome(for: url("https://x.com/b")) // failure, 60 s
        clock.advance(61)
        _ = await cache.outcome(for: url("https://x.com/c"))
        #expect(cache.cached(url("https://x.com/a")) != nil)
        #expect(cache.cached(url("https://x.com/c")) != nil)
    }

    @Test func aCancelledCallerGetsUnavailableAndTheSharedFetchStillCaches() async {
        let gate = GatedFetch()
        let cache = gatedCache(gate)
        let target = url("https://x.com/a")
        let cancelled = Task { @MainActor in await cache.outcome(for: target) }
        await yieldUntil { gate.calls.count == 1 }
        cancelled.cancel()
        #expect(await cancelled.value == .unavailable)
        #expect(cache.cached(target) == nil)
        let waiter = Task { @MainActor in await cache.outcome(for: target) }
        gate.finish("https://x.com/a", with: .success(preview("https://x.com/a")))
        #expect(await waiter.value == .preview(preview("https://x.com/a")))
        #expect(gate.calls.count == 1)
    }
}

/// Yields the main actor until `condition` holds (for state that is not observable).
@MainActor private func yieldUntil(_ condition: @MainActor () -> Bool) async {
    for _ in 0..<100_000 {
        if condition() || Task.isCancelled { return }
        await Task.yield()
    }
    Issue.record("yieldUntil: condition never held")
}
