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
        let registry = DiffSessionRegistry { key in DiffSession(session: key.session, scope: key.scope, source: { source }, sleep: { _ in }) }
        let key = DiffSessionKey(Self.session)
        let first = registry.acquire(key)
        let second = registry.acquire(key)
        #expect(first === second)
        #expect(registry.useCount(of: key) == 2)
        registry.release(key)
        #expect(registry.useCount(of: key) == 1)
        registry.release(key)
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
        #expect(try await source.blob("a", side: .base, sizeOnly: false) == nil)
        #expect(connection.blobCalls == ["base:a"])
        continuation.finish()
        await session.stop()
    }

    static func blob(_ path: String, _ side: DiffBlobSide, _ bytes: [UInt8]) -> DiffBlob {
        DiffBlob(sessionID: session, path: path, side: side, size: Int64(bytes.count), data: Data(bytes))
    }

    /// #1153: a side's bytes are asked once per file hash; a new hash asks again, a side the file lacks is nil.
    @Test func blobAsksOncePerHashAndSide() async throws {
        let connection = FakeDiffConnection()
        connection.blobResults["base:a.png"] = Self.blob("a.png", .base, [1, 2])
        connection.blobResults["current:a.png"] = Self.blob("a.png", .current, [3])
        let (events, continuation) = AsyncStream.makeStream(of: DiffSummary.self)
        connection.enqueue(.stream(Self.summary(1, files: [("a.png", "h1")]), events))
        let session = make(connection)
        session.start()
        await waitUntil { session.phase == .live }

        #expect(try await session.blob("a.png", side: .base, sizeOnly: false)?.data == Data([1, 2]))
        #expect(try await session.blob("a.png", side: .base, sizeOnly: false)?.data == Data([1, 2]))
        #expect(try await session.blob("a.png", side: .current, sizeOnly: false)?.size == 1)
        // A size-only ask is answered from the bytes already there.
        #expect(try await session.blob("a.png", side: .base, sizeOnly: true)?.size == 2)
        #expect(connection.blobCalls == ["base:a.png", "current:a.png"])

        continuation.yield(Self.summary(2, files: [("a.png", "h2")]))
        await waitUntil { session.summary?.revision == 2 }
        #expect(try await session.blob("a.png", side: .base, sizeOnly: true)?.data == nil)
        #expect(connection.blobCalls == ["base:a.png", "current:a.png", "base:a.png#size"])
        // A path the summary doesn't list is never asked for.
        #expect(try await session.blob("gone.png", side: .base, sizeOnly: false) == nil)
        #expect(connection.blobCalls.count == 3)
        continuation.finish()
        await session.stop()
    }

    @Test func aBlobFailureOtherThanNotFoundThrows() async throws {
        final class Link: @unchecked Sendable { var connection: FakeDiffConnection? = FakeDiffConnection() }
        let link = Link()
        let connection = try #require(link.connection)
        let (events, continuation) = AsyncStream.makeStream(of: DiffSummary.self)
        connection.enqueue(.stream(Self.summary(1, files: [("a.png", "h1")]), events))
        let session = DiffSession(session: Self.session, source: { link.connection }, backoff: .standard, sleep: { _ in try await Task.sleep(for: .milliseconds(5)) })
        session.start()
        await waitUntil { session.phase == .live }
        // No such side: nil. The connection gone: the read fails, so the card can say so.
        #expect(try await session.blob("a.png", side: .current, sizeOnly: false) == nil)
        link.connection = nil
        await #expect(throws: ClientError.self) { _ = try await session.blob("a.png", side: .base, sizeOnly: false) }
        continuation.finish()
        await session.stop()
    }

    /// Cached bytes stay within the budget: the oldest go first.
    @Test func cachedBlobsStayWithinTheBudget() async throws {
        let connection = FakeDiffConnection()
        connection.blobResults["base:a"] = Self.blob("a", .base, [1, 1, 1])
        connection.blobResults["base:b"] = Self.blob("b", .base, [2, 2, 2])
        let (events, continuation) = AsyncStream.makeStream(of: DiffSummary.self)
        connection.enqueue(.stream(Self.summary(1, files: [("a", "h1"), ("b", "h1")]), events))
        let session = DiffSession(
            session: Self.session, source: { connection }, backoff: .standard, sleep: { _ in try await Task.sleep(for: .milliseconds(5)) },
            blobBudget: 4
        )
        session.start()
        await waitUntil { session.phase == .live }
        _ = try await session.blob("a", side: .base, sizeOnly: false)
        _ = try await session.blob("b", side: .base, sizeOnly: false)
        _ = try await session.blob("b", side: .base, sizeOnly: false)
        _ = try await session.blob("a", side: .base, sizeOnly: false)
        #expect(connection.blobCalls == ["base:a", "base:b", "base:a"])
        continuation.finish()
        await session.stop()
    }

    // MARK: Scopes (#1154)

    @Test func anUncommittedSessionFollowsReadsAndLeavesItsOwnScope() async {
        let source = FakeDiffConnection()
        source.fileResults["a"] = Self.file("a", hash: "h1")
        source.blobResults["current:a"] = DiffBlob(sessionID: Self.session, path: "a", side: .current, size: 1, data: Data([1]))
        let (events, continuation) = AsyncStream.makeStream(of: DiffSummary.self)
        source.enqueue(.stream(Self.summary(1, files: [("a", "h1")]), events))
        let session = DiffSession(session: Self.session, scope: .uncommitted, source: { source }, sleep: { _ in })
        session.start()
        await waitUntil { session.phase == .live }
        await session.load("a")
        _ = try? await session.blob("a", side: .current, sizeOnly: false)
        continuation.finish()
        await session.stop()
        #expect(source.followScopes == [.uncommitted])
        #expect(source.fileTargets == [.live(.uncommitted)])
        #expect(source.blobTargets == [.live(.uncommitted)])
        #expect(source.unsubscribeScopes == [.uncommitted])
    }

    @Test func aRegistryKeepsOneSessionPerScope() {
        let source = FakeDiffConnection()
        let registry = DiffSessionRegistry { key in DiffSession(session: key.session, scope: key.scope, source: { source }, sleep: { _ in }) }
        let whole = registry.acquire(DiffSessionKey(Self.session))
        let uncommitted = registry.acquire(DiffSessionKey(Self.session, scope: .uncommitted))
        #expect(whole !== uncommitted)
        #expect(whole.scope == .session)
        #expect(uncommitted.scope == .uncommitted)
        registry.release(DiffSessionKey(Self.session))
        registry.release(DiffSessionKey(Self.session, scope: .uncommitted))
    }
}
