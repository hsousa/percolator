import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor
@Suite(.timeLimit(.minutes(1))) struct DiffSessionTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    static func summary(_ revision: UInt64, files: [(String, String)]) -> DiffSummary {
        DiffSummary(
            sessionID: session, revision: revision, base: "HEAD",
            files: files.map { DiffFileSummary(path: $0.0, status: .modified, additions: 1, deletions: 0, hash: $0.1) }, truncated: false
        )
    }

    static func file(_ path: String, hash: String) -> DiffFile {
        DiffFile(sessionID: session, path: path, hash: hash, isBinary: false, tooLarge: false, hunks: [])
    }

    private func make(_ source: FakeDiffConnection) -> DiffSession {
        DiffSession(session: Self.session, source: { source }, backoff: .standard, sleep: { _ in try await Task.sleep(for: .milliseconds(5)) })
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        _ = await waitFor(condition)
    }

    @Test func followsTheSummaryAndItsUpdates() async {
        let source = FakeDiffConnection()
        let (events, continuation) = AsyncStream.makeStream(of: DiffSummary.self)
        source.enqueue(.stream(Self.summary(1, files: [("a", "h1")]), events))
        let session = make(source)
        session.start()
        await waitUntil { session.phase == .live }
        #expect(session.summary?.files.map(\.path) == ["a"])

        continuation.yield(Self.summary(2, files: [("a", "h2"), ("b", "h3")]))
        await waitUntil { session.summary?.revision == 2 }
        #expect(session.summary?.files.map(\.path) == ["a", "b"])
        continuation.finish()
        await session.stop()
        #expect(source.unsubscribes == 1)
    }

    @Test func loadFetchesAFileOnceAndAgainWhenItsHashChanges() async {
        let source = FakeDiffConnection()
        source.fileResults["a"] = Self.file("a", hash: "h1")
        let (events, continuation) = AsyncStream.makeStream(of: DiffSummary.self)
        source.enqueue(.stream(Self.summary(1, files: [("a", "h1")]), events))
        let session = make(source)
        session.start()
        await waitUntil { session.phase == .live }

        await session.load("a")
        await session.load("a")
        #expect(source.fileCalls == ["a"])
        #expect(session.files["a"]?.hash == "h1")

        source.fileResults["a"] = Self.file("a", hash: "h2")
        continuation.yield(Self.summary(2, files: [("a", "h2")]))
        await waitUntil { session.summary?.revision == 2 }
        await session.load("a")
        #expect(source.fileCalls == ["a", "a"])
        #expect(session.files["a"]?.hash == "h2")
        continuation.finish()
        await session.stop()
    }

    @Test func aLoadForANewHashIsNotSkippedBehindAnOlderFetchInFlight() async {
        let source = FakeDiffConnection()
        source.fileResults["a"] = Self.file("a", hash: "h1")
        let (events, continuation) = AsyncStream.makeStream(of: DiffSummary.self)
        source.enqueue(.stream(Self.summary(1, files: [("a", "h1")]), events))
        let session = make(source)
        session.start()
        await waitUntil { session.phase == .live }

        source.holdFirstFile()
        let stale = Task { await session.load("a") }
        await waitUntil { source.fileCalls.count == 1 }

        source.fileResults["a"] = Self.file("a", hash: "h2")
        continuation.yield(Self.summary(2, files: [("a", "h2")]))
        await waitUntil { session.summary?.revision == 2 }
        await session.load("a")
        #expect(session.files["a"]?.hash == "h2")

        source.releaseHeldFile()
        await stale.value
        #expect(source.fileCalls == ["a", "a"])
        #expect(session.files["a"]?.hash == "h2") // the older fetch must not overwrite it
        continuation.finish()
        await session.stop()
    }

    @Test func filesNoLongerInTheSummaryAreForgotten() async {
        let source = FakeDiffConnection()
        source.fileResults["a"] = Self.file("a", hash: "h1")
        let (events, continuation) = AsyncStream.makeStream(of: DiffSummary.self)
        source.enqueue(.stream(Self.summary(1, files: [("a", "h1")]), events))
        let session = make(source)
        session.start()
        await waitUntil { session.phase == .live }
        await session.load("a")
        continuation.yield(Self.summary(2, files: []))
        await waitUntil { session.summary?.revision == 2 }
        #expect(session.files.isEmpty)
        continuation.finish()
        await session.stop()
    }

    @Test func resubscribesAfterTheStreamEnds() async {
        let source = FakeDiffConnection()
        let (first, firstContinuation) = AsyncStream.makeStream(of: DiffSummary.self)
        let (second, secondContinuation) = AsyncStream.makeStream(of: DiffSummary.self)
        source.enqueue(.stream(Self.summary(1, files: [("a", "h1")]), first))
        source.enqueue(.stream(Self.summary(1, files: [("a", "h9")]), second))
        let session = make(source)
        session.start()
        await waitUntil { session.phase == .live }
        firstContinuation.finish()
        await waitUntil { source.followCalls == 2 && session.summary?.files.first?.hash == "h9" }
        #expect(session.phase == .live)
        secondContinuation.finish()
        await session.stop()
    }

    @Test func aPlainFolderMakesTheSessionUnavailableWithoutRetrying() async {
        let source = FakeDiffConnection()
        source.enqueue(.failure(ProtocolError(code: .notAGitRepo, message: "demo is not a git repository")))
        let session = make(source)
        session.start()
        await waitUntil { session.phase != .loading }
        #expect(session.phase == .unavailable("demo is not a git repository"))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(source.followCalls == 1)
        await session.stop()
    }

    @Test func aNetworkFailureBacksOffAndRetries() async {
        let source = FakeDiffConnection()
        source.enqueue(.networkFailure)
        let (events, continuation) = AsyncStream.makeStream(of: DiffSummary.self)
        source.enqueue(.stream(Self.summary(1, files: [("a", "h1")]), events))
        let session = make(source)
        session.start()
        await waitUntil { session.phase == .live }
        #expect(source.followCalls == 2)
        continuation.finish()
        await session.stop()
    }

    @Test func theRegistrySharesOneSessionAndStopsItWithTheLastRelease() async {
        let source = FakeDiffConnection()
        let (events, continuation) = AsyncStream.makeStream(of: DiffSummary.self)
        source.enqueue(.stream(Self.summary(1, files: []), events))
        let registry = DiffSessionRegistry { id in DiffSession(session: id, source: { source }, sleep: { _ in }) }
        let first = registry.acquire(Self.session)
        let second = registry.acquire(Self.session)
        #expect(first === second)
        #expect(registry.useCount(of: Self.session) == 2)
        registry.release(Self.session)
        #expect(registry.useCount(of: Self.session) == 1)
        registry.release(Self.session)
        continuation.finish()
        _ = await waitFor { source.unsubscribes != 0 }
        #expect(source.unsubscribes == 1)
        #expect(source.followCalls == 1)
    }

    /// Views read a `DiffSource` (#1152): the session's summary, hunks and loads come through it unchanged; no blob reads
    /// until `diff.blob` (#1153).
    @Test func theSessionServesViewsAsADiffSource() async throws {
        let connection = FakeDiffConnection()
        connection.fileResults["a"] = Self.file("a", hash: "h1")
        let (events, continuation) = AsyncStream.makeStream(of: DiffSummary.self)
        connection.enqueue(.stream(Self.summary(1, files: [("a", "h1")]), events))
        let session = make(connection)
        let source: any DiffSource = session
        session.start()
        await waitUntil { source.phase == .live }
        #expect(source.summary?.files.map(\.path) == ["a"])
        await source.load("a")
        #expect(source.files["a"]?.hash == "h1")
        #expect(source.failure == nil)
        #expect(try await source.blob("a", side: .base) == nil)
        #expect(try await source.blob("a", side: .current) == nil)
        continuation.finish()
        await session.stop()
    }
}
