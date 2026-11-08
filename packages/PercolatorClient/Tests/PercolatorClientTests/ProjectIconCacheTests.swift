import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct ProjectIconCacheTests {
    private let project = Fixtures.project().id

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func bump() { lock.withLock { count += 1 } }
    }

    @Test func effectiveIconIsTheResolvedIconAndNilWhenAbsent() {
        #expect(ProjectSettings().effectiveIcon == nil)
        let resolved = ResolvedProjectIcon.image(path: "a.png", token: "t")
        #expect(ProjectSettings(resolvedIcon: resolved).effectiveIcon == resolved)
    }

    @Test(.timeLimit(.minutes(1)))
    func concurrentCallersShareOneFetchAndGetTheDataAfterItLoads() async {
        let counter = Counter()
        let gate = AsyncStream<Void>.makeStream()
        let cache = ProjectIconCache { _, _ in
            counter.bump()
            for await _ in gate.stream { break }
            return ProjectIconImage(data: Data([1, 2]), type: "png", token: "t1")
        }
        #expect(cache.image(for: project, token: "t1") == nil)
        #expect(cache.image(for: project, token: "t1") == nil)
        gate.continuation.yield()
        await waitUntil { cache.image(for: self.project, token: "t1") != nil }
        #expect(cache.image(for: project, token: "t1") == Data([1, 2]))
        #expect(counter.value == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func aNewTokenFetchesAgain() async {
        let counter = Counter()
        let cache = ProjectIconCache { _, _ in
            counter.bump()
            return ProjectIconImage(data: Data([UInt8(counter.value)]), type: "png", token: "x")
        }
        _ = cache.image(for: project, token: "t1")
        await waitUntil { cache.image(for: self.project, token: "t1") != nil }
        _ = cache.image(for: project, token: "t2")
        await waitUntil { cache.image(for: self.project, token: "t2") != nil }
        #expect(counter.value == 2)
        #expect(cache.image(for: project, token: "t2") == Data([2]))
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedTokenIsNotRetriedUntilTheTokenChanges() async {
        let counter = Counter()
        let cache = ProjectIconCache { _, _ in
            counter.bump()
            throw ProtocolError(code: .notFound, message: "gone")
        }
        #expect(cache.image(for: project, token: "t1") == nil)
        await cache.waitForFetches()
        #expect(cache.image(for: project, token: "t1") == nil)
        #expect(cache.image(for: project, token: "t1") == nil)
        await cache.waitForFetches()
        #expect(counter.value == 1)
        _ = cache.image(for: project, token: "t2")
        await cache.waitForFetches()
        #expect(counter.value == 2)
    }

    /// A transport failure (disconnect, timeout) is not remembered: the next render asks again.
    @Test(.timeLimit(.minutes(1)))
    func aTransportFailureIsRetriedOnTheNextCall() async {
        let counter = Counter()
        let cache = ProjectIconCache { _, _ in
            counter.bump()
            if counter.value == 1 { throw ClientError.connectionClosed }
            return ProjectIconImage(data: Data([5]), type: "png", token: "t1")
        }
        #expect(cache.image(for: project, token: "t1") == nil)
        await cache.waitForFetches()
        #expect(counter.value == 1)
        #expect(cache.image(for: project, token: "t1") == nil)
        await cache.waitForFetches()
        #expect(counter.value == 2)
        #expect(cache.image(for: project, token: "t1") == Data([5]))
    }

    private func previewCache(
        _ counter: Counter, _ answer: @escaping @Sendable (String, Int) throws -> ProjectIconImage
    ) -> ProjectIconCache {
        ProjectIconCache(
            fetch: { _, _ in throw ProtocolError(code: .notFound, message: "unused") },
            preview: { _, path, _ in
                counter.bump()
                return try answer(path, counter.value)
            })
    }

    @Test(.timeLimit(.minutes(1)))
    func previewsAreKeyedByPathAndShareOneFetch() async {
        let counter = Counter()
        let cache = previewCache(counter) { path, _ in ProjectIconImage(data: Data(path.utf8), type: "png", token: "x") }
        #expect(cache.preview(for: project, path: "a.png", token: "t") == nil)
        #expect(cache.preview(for: project, path: "a.png", token: "t") == nil)
        #expect(cache.preview(for: project, path: "b.icon", token: "t") == nil)
        await cache.waitForFetches()
        #expect(counter.value == 2)
        #expect(cache.preview(for: project, path: "a.png", token: "t") == Data("a.png".utf8))
        #expect(cache.preview(for: project, path: "b.icon", token: "t") == Data("b.icon".utf8))
        let other = QualifiedID<ProjectTag>(host: project.host, local: "other")
        #expect(cache.preview(for: other, path: "a.png", token: "t") == nil)
        await cache.waitForFetches()
        #expect(counter.value == 3)
    }

    @Test(.timeLimit(.minutes(1)))
    func aPreviewWithANewTokenFetchesAgain() async {
        let counter = Counter()
        let cache = previewCache(counter) { _, count in ProjectIconImage(data: Data([UInt8(count)]), type: "png", token: "x") }
        _ = cache.preview(for: project, path: "a.png", token: "t1")
        await cache.waitForFetches()
        _ = cache.preview(for: project, path: "a.png", token: "t2")
        await cache.waitForFetches()
        #expect(cache.preview(for: project, path: "a.png", token: "t2") == Data([2]))
        #expect(counter.value == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedPreviewIsNotRetriedButATransportFailureIs() async {
        let counter = Counter()
        let cache = previewCache(counter) { path, count in
            if path == "bad.png" { throw ProtocolError(code: .invalidRequest, message: "no") }
            if count == 2 { throw ClientError.connectionClosed }
            return ProjectIconImage(data: Data([7]), type: "png", token: "x")
        }
        _ = cache.preview(for: project, path: "bad.png", token: "t")
        await cache.waitForFetches()
        _ = cache.preview(for: project, path: "bad.png", token: "t")
        await cache.waitForFetches()
        #expect(counter.value == 1)
        _ = cache.preview(for: project, path: "ok.png", token: "t")
        await cache.waitForFetches()
        #expect(counter.value == 2)
        #expect(cache.preview(for: project, path: "ok.png", token: "t") == nil)
        #expect(cache.preview(for: project, path: "ok.png", token: "t") == nil)
        await cache.waitForFetches()
        #expect(counter.value == 3)
        #expect(cache.preview(for: project, path: "ok.png", token: "t") == Data([7]))
    }

    @Test(.timeLimit(.minutes(1)))
    func previewStateIsLoadingInFlightThenLoaded() async {
        let counter = Counter()
        let cache = previewCache(counter) { _, _ in ProjectIconImage(data: Data([3]), type: "png", token: "x") }
        #expect(cache.previewState(for: project, path: "a.png", token: "t") == .loading)
        #expect(cache.previewState(for: project, path: "a.png", token: "t") == .loading)
        await cache.waitForFetches()
        #expect(cache.previewState(for: project, path: "a.png", token: "t") == .loaded(Data([3])))
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedPreviewIsFailedAndAnotherTokenResetsIt() async {
        let counter = Counter()
        let cache = previewCache(counter) { _, count in
            if count == 1 { throw ProtocolError(code: .notFound, message: "gone") }
            return ProjectIconImage(data: Data([5]), type: "png", token: "x")
        }
        #expect(cache.previewState(for: project, path: "a.png", token: "t") == .loading)
        await cache.waitForFetches()
        #expect(cache.previewState(for: project, path: "a.png", token: "t") == .failed)
        #expect(cache.previewState(for: project, path: "a.png", token: "t") == .failed)
        #expect(counter.value == 1)
        #expect(cache.previewState(for: project, path: "a.png", token: "u") == .loading)
        await cache.waitForFetches()
        #expect(cache.previewState(for: project, path: "a.png", token: "u") == .loaded(Data([5])))
    }

    @Test(.timeLimit(.minutes(1)))
    func aTransportFailureShowsFailedThenRetriesOnALaterRender() async {
        let counter = Counter()
        let cache = previewCache(counter) { _, count in
            if count == 1 { throw ClientError.connectionClosed }
            return ProjectIconImage(data: Data([9]), type: "png", token: "x")
        }
        #expect(cache.previewState(for: project, path: "a.png", token: "t") == .loading)
        await cache.waitForFetches()
        // The render the failure itself causes: failed, no retry (no loop).
        #expect(cache.previewState(for: project, path: "a.png", token: "t") == .failed)
        #expect(counter.value == 1)
        // A later render retries; the retry's answer replaces the failure.
        _ = cache.previewState(for: project, path: "a.png", token: "t")
        await cache.waitForFetches()
        #expect(counter.value == 2)
        #expect(cache.previewState(for: project, path: "a.png", token: "t") == .loaded(Data([9])))
    }

    @Test(.timeLimit(.minutes(1)))
    func previewsAreBounded() async {
        let counter = Counter()
        let cache = previewCache(counter) { _, _ in ProjectIconImage(data: Data([1]), type: "png", token: "x") }
        for index in 0...ProjectIconCache.maxPreviews {
            _ = cache.preview(for: project, path: "\(index).png", token: "t")
            await cache.waitForFetches()
        }
        #expect(cache.previewCount == ProjectIconCache.maxPreviews)
        #expect(cache.preview(for: project, path: "\(ProjectIconCache.maxPreviews).png", token: "t") == Data([1]))
        // The oldest was evicted: asking again fetches.
        let before = counter.value
        _ = cache.preview(for: project, path: "0.png", token: "t")
        await cache.waitForFetches()
        #expect(counter.value == before + 1)
    }

    /// Tiles ask `tilePixels` and previews `previewPixels`; each pixel size is its own entry.
    @Test(.timeLimit(.minutes(1)))
    func pixelSizesAreSeparateEntriesAndReachTheFetch() async {
        let asked = Asked()
        let cache = ProjectIconCache(
            fetch: { _, pixels in
                asked.append("tile \(pixels)")
                return ProjectIconImage(data: Data([UInt8(pixels / 64)]), type: "png", token: "t")
            },
            preview: { _, path, pixels in
                asked.append("\(path) \(pixels)")
                return ProjectIconImage(data: Data([UInt8(pixels / 64)]), type: "png", token: "x")
            })
        _ = cache.image(for: project, token: "t")
        _ = cache.image(for: project, token: "t", pixels: 256)
        _ = cache.preview(for: project, path: "a.png", token: "x")
        _ = cache.preview(for: project, path: "a.png", token: "x", pixels: 64)
        await cache.waitForFetches()
        #expect(asked.values.sorted() == ["a.png 256", "a.png 64", "tile 128", "tile 256"])
        #expect(cache.image(for: project, token: "t") == Data([2]))
        #expect(cache.image(for: project, token: "t", pixels: 256) == Data([4]))
        #expect(cache.preview(for: project, path: "a.png", token: "x") == Data([4]))
        #expect(cache.preview(for: project, path: "a.png", token: "x", pixels: 64) == Data([1]))
        #expect(ProjectIconCache.tilePixels == 128 && ProjectIconCache.previewPixels == 256)
    }

    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        var values: [String] { lock.withLock { list } }
        func append(_ value: String) { lock.withLock { list.append(value) } }
    }

    /// The bytes are kept under the daemon's answered token too (the file changed since the settings named `t1`):
    /// the settings' next token, `t2`, is served without a second fetch.
    @Test(.timeLimit(.minutes(1)))
    func theAnsweredTokenServesWithoutRefetching() async {
        let counter = Counter()
        let cache = ProjectIconCache { _, _ in
            counter.bump()
            return ProjectIconImage(data: Data([8]), type: "png", token: "t2")
        }
        _ = cache.image(for: project, token: "t1")
        await cache.waitForFetches()
        #expect(cache.image(for: project, token: "t1") == Data([8]))
        #expect(cache.image(for: project, token: "t2") == Data([8]))
        #expect(counter.value == 1)
    }
}
