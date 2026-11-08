import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// A clock the test moves by hand.
final class PreviewClock: Sendable {
    private let date = Mutex(Date(timeIntervalSince1970: 1_000_000))
    var now: @Sendable () -> Date { { self.date.withLock { $0 } } }
    func advance(_ seconds: TimeInterval) { date.withLock { $0 += seconds } }
}

/// A provider whose answer is scripted per URL; counts calls and how many run at once. `gated` holds each call open until
/// `release(_:)` (cancelling the caller ends the wait with `CancellationError`). Each call is announced on `started` once
/// its gate is registered.
final class ScriptedProvider: LinkPreviewProvider {
    enum Answer: Sendable {
        case preview(String)
        case notMine
        case unavailable
        case unexpected
        /// A `ProtocolError` with this code.
        case failing(ProtocolError.Code)
        /// `CancellationError` although nobody cancelled the call.
        case cancellation
    }

    private struct State {
        var calls: [String] = []
        var running = 0
        var maxRunning = 0
        var nextGate = 0
        var gates: [String: [(id: Int, gate: AsyncStream<Void>.Continuation)]] = [:]
    }

    private let state = Mutex(State())
    private let answer: @Sendable (URL) -> Answer
    private let gated: Bool
    /// The gate wait outlives the caller's cancellation and the call answers anyway (a provider deaf to cancellation).
    private let ignoresCancellation: Bool
    let started: AsyncStream<String>
    private let startedContinuation: AsyncStream<String>.Continuation

    init(gated: Bool = false, ignoresCancellation: Bool = false, answer: @escaping @Sendable (URL) -> Answer) {
        self.gated = gated
        self.ignoresCancellation = ignoresCancellation
        self.answer = answer
        (started, startedContinuation) = AsyncStream.makeStream()
    }

    convenience init(gated: Bool = false, ignoresCancellation: Bool = false, _ fixed: Answer) {
        self.init(gated: gated, ignoresCancellation: ignoresCancellation) { _ in fixed }
    }

    var calls: [String] { state.withLock { $0.calls } }
    var maxRunning: Int { state.withLock { $0.maxRunning } }
    var running: Int { state.withLock { $0.running } }
    func calls(for url: String) -> Int { calls.filter { $0 == url }.count }

    /// Lets the oldest held call for `url` finish.
    func release(_ url: String) {
        let gate = state.withLock { state -> AsyncStream<Void>.Continuation? in
            guard var held = state.gates[url], !held.isEmpty else { return nil }
            let first = held.removeFirst()
            state.gates[url] = held
            return first.gate
        }
        gate?.yield()
        gate?.finish()
    }

    func preview(for url: URL) async throws -> LinkPreview? {
        let key = url.absoluteString
        let gate: (id: Int, stream: AsyncStream<Void>)? = state.withLock { state in
            state.calls.append(key)
            state.running += 1
            state.maxRunning = max(state.maxRunning, state.running)
            guard gated else { return nil }
            let (stream, continuation) = AsyncStream<Void>.makeStream()
            state.nextGate += 1
            state.gates[key, default: []].append((state.nextGate, continuation))
            return (state.nextGate, stream)
        }
        defer { state.withLock { $0.running -= 1 } }
        startedContinuation.yield(key)
        if let gate {
            if ignoresCancellation {
                // An unstructured task is not cancelled with its awaiter, and awaiting its value ignores cancellation.
                let stream = gate.stream
                await Task { for await _ in stream { break } }.value
            } else {
                for await _ in gate.stream { break }
                // A cancelled call's gate is no longer held: `release` must reach the calls still waiting.
                state.withLock { $0.gates[key]?.removeAll { $0.id == gate.id } }
                try Task.checkCancellation()
            }
        }
        switch answer(url) {
        case .preview(let title):
            return LinkPreview(url: key, kind: .generic, title: title, fetchedAt: Date(timeIntervalSince1970: 0))
        case .notMine:
            return nil
        case .unavailable:
            throw ProtocolError(code: .previewUnavailable, message: "scripted")
        case .unexpected:
            throw URLError(.badServerResponse)
        case .failing(let code):
            throw ProtocolError(code: code, message: "scripted")
        case .cancellation:
            throw CancellationError()
        }
    }
}

/// Waits for the next `n` announced calls.
func nextStarts(_ provider: ScriptedProvider, _ n: Int) async -> [String] {
    var seen: [String] = []
    for await url in provider.started {
        seen.append(url)
        if seen.count == n { break }
    }
    return seen
}

extension LinkPreviewService {
    /// Yields (no sleeps) until `condition` holds; records an issue after `maxYields` so a broken condition fails fast.
    func waitUntil(
        _ what: String, maxYields: Int = 100_000, sourceLocation: SourceLocation = #_sourceLocation,
        _ condition: () -> Bool
    ) async {
        for _ in 0..<maxYields {
            if condition() { return }
            await Task.yield()
        }
        if !condition() { Issue.record("gave up waiting for \(what)", sourceLocation: sourceLocation) }
    }

    /// Until `n` callers wait on `url`'s in-flight lookup.
    func waitForWaiters(_ n: Int, on url: String, sourceLocation: SourceLocation = #_sourceLocation) async {
        await waitUntil("\(n) waiters on \(url)", sourceLocation: sourceLocation) { self.waiters(on: url) >= n }
    }

    /// Until `n` lookups wait for a slot.
    func waitForQueuedLookups(_ n: Int, sourceLocation: SourceLocation = #_sourceLocation) async {
        await waitUntil("\(n) queued lookups", sourceLocation: sourceLocation) { self.queuedLookups >= n }
    }

    /// Until `n` lookups have completed (stored or dropped their outcome).
    func waitForCompletedLookups(_ n: Int, sourceLocation: SourceLocation = #_sourceLocation) async {
        await waitUntil("\(n) completed lookups", sourceLocation: sourceLocation) { self.completedLookups >= n }
    }
}

func errorCode(_ body: () async throws -> LinkPreview) async -> ProtocolError.Code? {
    do {
        _ = try await body()
        return nil
    } catch let error as ProtocolError {
        return error.code
    } catch {
        return nil
    }
}

@Suite(.timeLimit(.minutes(1))) struct LinkPreviewServiceTests {
    let clock = PreviewClock()

    func service(_ providers: [any LinkPreviewProvider], capacity: Int = 256) -> LinkPreviewService {
        LinkPreviewService(providers: providers, now: clock.now, capacity: capacity)
    }

    // MARK: Provider order

    @Test func aProviderThatIsNotTheOwnerFallsThroughToTheNext() async throws {
        let first = ScriptedProvider(.notMine)
        let second = ScriptedProvider(.preview("Second"))
        let preview = try await service([first, second]).preview("https://x.com/a")
        #expect(preview.title == "Second")
        #expect(first.calls == ["https://x.com/a"])
        #expect(second.calls == ["https://x.com/a"])
    }

    @Test func theFirstProviderThatAnswersWins() async throws {
        let first = ScriptedProvider(.preview("First"))
        let second = ScriptedProvider(.preview("Second"))
        #expect(try await service([first, second]).preview("https://x.com/a").title == "First")
        #expect(second.calls.isEmpty)
    }

    @Test func aProviderFailureDoesNotFallThrough() async throws {
        let first = ScriptedProvider(.unavailable)
        let second = ScriptedProvider(.preview("Second"))
        let s = service([first, second])
        #expect(await errorCode { try await s.preview("https://x.com/a") } == .previewUnavailable)
        #expect(second.calls.isEmpty)
    }

    @Test func noProviderAnsweringIsPreviewUnavailable() async throws {
        let s = service([ScriptedProvider(.notMine), ScriptedProvider(.notMine)])
        #expect(await errorCode { try await s.preview("https://x.com/a") } == .previewUnavailable)
    }

    @Test func anInvalidURLIsInvalidRequestAndReachesNoProvider() async throws {
        let provider = ScriptedProvider(.preview("P"))
        let s = service([provider])
        for raw in ["ftp://x.com/a", "not a url", "https://user:pw@x.com/"] {
            #expect(await errorCode { try await s.preview(raw) } == .invalidRequest)
            // Never cached: asking again still answers invalidRequest, still without a provider call.
            #expect(await errorCode { try await s.preview(raw) } == .invalidRequest)
        }
        #expect(provider.calls.isEmpty)
    }

    @Test func anUnexpectedProviderErrorBecomesPreviewUnavailableAndIsCached() async throws {
        let provider = ScriptedProvider(.unexpected)
        let s = service([provider])
        #expect(await errorCode { try await s.preview("https://x.com/a") } == .previewUnavailable)
        #expect(await errorCode { try await s.preview("https://x.com/a") } == .previewUnavailable)
        #expect(provider.calls.count == 1)
    }

    @Test func aProtocolErrorWithAnotherCodeBecomesPreviewUnavailableAndIsCached() async throws {
        let provider = ScriptedProvider(.failing(.internalError))
        let s = service([provider])
        #expect(await errorCode { try await s.preview("https://x.com/a") } == .previewUnavailable)
        #expect(await errorCode { try await s.preview("https://x.com/a") } == .previewUnavailable)
        #expect(provider.calls.count == 1)
    }

    @Test func aProviderCancellationNobodyAskedForIsPreviewUnavailableAndNotCached() async throws {
        let provider = ScriptedProvider(.cancellation)
        let s = service([provider])
        #expect(await errorCode { try await s.preview("https://x.com/a") } == .previewUnavailable)
        #expect(await errorCode { try await s.preview("https://x.com/a") } == .previewUnavailable)
        #expect(provider.calls.count == 2)
    }

    // MARK: Cache

    @Test func aSuccessIsCachedForFiveMinutes() async throws {
        let provider = ScriptedProvider(.preview("P"))
        let s = service([provider])
        _ = try await s.preview("https://x.com/a")
        clock.advance(299)
        _ = try await s.preview("https://x.com/a")
        #expect(provider.calls.count == 1)
        clock.advance(2)
        _ = try await s.preview("https://x.com/a")
        #expect(provider.calls.count == 2)
    }

    @Test func aFailureIsCachedForSixtySeconds() async throws {
        let provider = ScriptedProvider(.unavailable)
        let s = service([provider])
        #expect(await errorCode { try await s.preview("https://x.com/a") } == .previewUnavailable)
        clock.advance(59)
        #expect(await errorCode { try await s.preview("https://x.com/a") } == .previewUnavailable)
        #expect(provider.calls.count == 1)
        clock.advance(2)
        #expect(await errorCode { try await s.preview("https://x.com/a") } == .previewUnavailable)
        #expect(provider.calls.count == 2)
    }

    @Test func keysAreNormalised() async throws {
        let provider = ScriptedProvider(.preview("P"))
        let s = service([provider])
        _ = try await s.preview("HTTPS://X.com/a#f")
        _ = try await s.preview("https://x.com/a")
        #expect(provider.calls == ["https://x.com/a"])
    }

    @Test func thePreviewCarriesTheURLAsRequested() async throws {
        let provider = ScriptedProvider(.preview("P"))
        let s = service([provider])
        #expect(try await s.preview("HTTPS://X.com/a#f").url == "HTTPS://X.com/a#f")
        // Same cache entry, the second spelling's own string.
        #expect(try await s.preview("https://x.com/a").url == "https://x.com/a")
        #expect(provider.calls.count == 1)
    }

    @Test func sharedWaitersEachGetTheirOwnURL() async throws {
        let provider = ScriptedProvider(gated: true, .preview("P"))
        let s = service([provider])
        let a = Task { try await s.preview("https://x.com/a") }
        _ = await nextStarts(provider, 1)
        let b = Task { try await s.preview("https://X.com/a#b") }
        await s.waitForWaiters(2, on: "https://x.com/a")
        provider.release("https://x.com/a")
        #expect(try await a.value.url == "https://x.com/a")
        #expect(try await b.value.url == "https://X.com/a#b")
        #expect(provider.calls.count == 1)
    }

    @Test func pastCapacityTheOldestEntryIsEvicted() async throws {
        let provider = ScriptedProvider(.preview("P"))
        let s = service([provider])
        for i in 0..<257 { _ = try await s.preview("https://x.com/\(i)") }
        #expect(provider.calls.count == 257)
        _ = try await s.preview("https://x.com/256")
        #expect(provider.calls.count == 257)
        _ = try await s.preview("https://x.com/0")
        #expect(provider.calls(for: "https://x.com/0") == 2)
    }

    @Test func anExpiredEntryDoesNotCountTowardCapacity() async throws {
        let provider = ScriptedProvider(.preview("P"))
        let s = service([provider], capacity: 2)
        _ = try await s.preview("https://x.com/old")
        clock.advance(301)
        _ = try await s.preview("https://x.com/a")
        _ = try await s.preview("https://x.com/b")
        _ = try await s.preview("https://x.com/a")
        _ = try await s.preview("https://x.com/b")
        #expect(provider.calls == ["https://x.com/old", "https://x.com/a", "https://x.com/b"])
    }

    // MARK: Cancellation and sharing

    @Test func aCancelledCallerCachesNothing() async throws {
        let provider = ScriptedProvider(gated: true, .preview("P"))
        let s = service([provider])
        let caller = Task { try await s.preview("https://x.com/a") }
        _ = await nextStarts(provider, 1)
        caller.cancel()
        await #expect(throws: CancellationError.self) { try await caller.value }
        let again = Task { try await s.preview("https://x.com/a") }
        _ = await nextStarts(provider, 1)
        provider.release("https://x.com/a")
        #expect(try await again.value.title == "P")
        #expect(provider.calls.count == 2)
    }

    @Test func concurrentRequestsShareOneLookup() async throws {
        let provider = ScriptedProvider(gated: true, .preview("P"))
        let s = service([provider])
        let a = Task { try await s.preview("https://x.com/a") }
        _ = await nextStarts(provider, 1)
        let b = Task { try await s.preview("https://X.com/a#other") }
        await s.waitForWaiters(2, on: "https://x.com/a")
        provider.release("https://x.com/a")
        let first = try await a.value
        var second = try await b.value
        #expect(second.url == "https://X.com/a#other")
        // One answer, each with its own requested URL.
        second.url = first.url
        #expect(first == second)
        #expect(provider.calls.count == 1)
    }

    @Test func aWaiterLeavingDoesNotCancelTheLookupForTheOthers() async throws {
        let provider = ScriptedProvider(gated: true, .preview("P"))
        let s = service([provider])
        let a = Task { try await s.preview("https://x.com/a") }
        _ = await nextStarts(provider, 1)
        let b = Task { try await s.preview("https://x.com/a") }
        await s.waitForWaiters(2, on: "https://x.com/a")
        a.cancel()
        await #expect(throws: CancellationError.self) { try await a.value }
        provider.release("https://x.com/a")
        #expect(try await b.value.title == "P")
        #expect(provider.calls.count == 1)
        // The result was cached for later callers.
        _ = try await s.preview("https://x.com/a")
        #expect(provider.calls.count == 1)
    }

    @Test func atMostFourLookupsRunAtOnce() async throws {
        let provider = ScriptedProvider(gated: true, .preview("P"))
        let s = service([provider])
        let urls = (0..<6).map { "https://x.com/\($0)" }
        let tasks = urls.map { url in Task { try await s.preview(url) } }
        var started = await nextStarts(provider, 4)
        await s.waitForQueuedLookups(2)
        #expect(provider.running == 4)
        // Each freed slot lets exactly one queued lookup start.
        provider.release(started[0])
        started += await nextStarts(provider, 1)
        provider.release(started[1])
        started += await nextStarts(provider, 1)
        #expect(Set(started) == Set(urls))
        for url in started[2...] { provider.release(url) }
        for task in tasks { #expect(try await task.value.title == "P") }
        #expect(provider.maxRunning == 4)
        #expect(provider.calls.count == 6)
    }

    @Test func aLookupCancelledWhileQueuedGivesUpItsPlace() async throws {
        let provider = ScriptedProvider(gated: true, .preview("P"))
        let s = service([provider])
        let running = (0..<4).map { i in Task { try await s.preview("https://x.com/\(i)") } }
        let started = await nextStarts(provider, 4)
        let queued = Task { try await s.preview("https://x.com/queued") }
        let next = Task { try await s.preview("https://x.com/next") }
        await s.waitForQueuedLookups(2)
        queued.cancel()
        await #expect(throws: CancellationError.self) { try await queued.value }
        provider.release(started[0])
        #expect(await nextStarts(provider, 1) == ["https://x.com/next"])
        provider.release("https://x.com/next")
        _ = try await next.value
        for url in started[1...] { provider.release(url) }
        for task in running { _ = try await task.value }
        #expect(provider.calls(for: "https://x.com/queued") == 0)
    }

    @Test func anAbandonedLookupThatSucceedsAnywayIsDroppedAndLeavesTheNewerLookupInPlace() async throws {
        let provider = ScriptedProvider(gated: true, ignoresCancellation: true, .preview("P"))
        let s = service([provider])
        let url = "https://x.com/a"
        let abandoned = Task { try await s.preview(url) }
        _ = await nextStarts(provider, 1)
        abandoned.cancel()
        await #expect(throws: CancellationError.self) { try await abandoned.value }
        // The first lookup is abandoned but its provider call is still running: a new caller starts a second one.
        let newer = Task { try await s.preview(url) }
        _ = await nextStarts(provider, 1)
        // The abandoned call answers (oldest gate first) and its lookup completes.
        provider.release(url)
        await s.waitForCompletedLookups(1)
        // Not cached, and the newer lookup is still the in-flight one: a third caller joins it.
        let third = Task { try await s.preview(url) }
        await s.waitForWaiters(2, on: url)
        provider.release(url)
        #expect(try await newer.value.title == "P")
        #expect(try await third.value.title == "P")
        #expect(provider.calls.count == 2)
    }
}

@Suite(.timeLimit(.minutes(1))) struct LinkPreviewRoutingTests {
    func handler(_ f: ManagerFixture, _ linkPreviews: LinkPreviewService?) -> RequestHandler {
        RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host,
            gate: .test, linkPreviews: linkPreviews
        )
    }

    @Test func linkPreviewIsAnsweredByTheService() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = handler(f, LinkPreviewService(providers: [ScriptedProvider(.preview("Hello"))]))
        let response = await h.handle(.linkPreview(LinkPreviewParams(url: "https://x.com/a")))
        guard case .linkPreview(let preview) = response else { Issue.record("expected linkPreview, got \(response)"); return }
        #expect(preview.title == "Hello")
    }

    @Test func aServiceErrorIsAFailureWithItsCode() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = handler(f, LinkPreviewService(providers: [ScriptedProvider(.unavailable)]))
        guard case .failure(let error) = await h.handle(.linkPreview(LinkPreviewParams(url: "https://x.com/a"))) else {
            Issue.record("expected failure")
            return
        }
        #expect(error.code == .previewUnavailable)
        guard case .failure(let invalid) = await h.handle(.linkPreview(LinkPreviewParams(url: "ftp://x.com"))) else {
            Issue.record("expected failure")
            return
        }
        #expect(invalid.code == .invalidRequest)
    }

    @Test func withoutAServiceLinkPreviewIsUnavailable() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        guard case .failure(let error) = await handler(f, nil).handle(.linkPreview(LinkPreviewParams(url: "https://x.com/a"))) else {
            Issue.record("expected failure")
            return
        }
        #expect(error.code == .previewUnavailable)
    }
}
