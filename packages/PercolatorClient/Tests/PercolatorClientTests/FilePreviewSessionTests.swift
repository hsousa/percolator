import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct FilePreviewSessionTests {
    nonisolated static let host = HostID(rawValue: "h")
    static let session = SessionID(host: host, local: "s")
    static let key = FilePreviewKey(session: session, path: "docs/spec.md")
    static let notFound = ProtocolError(code: .notFound, message: "No such file")

    private func make(_ source: FakeFilePreviewSource, clock: ManualClock = ManualClock(), chunk: Int = 4, topics: FakeTopics? = nil) -> FilePreviewSession {
        FilePreviewSession(
            key: Self.key, source: { source }, backoff: .standard, clock: clock, chunkLength: chunk,
            topic: topics.map { SessionTopic($0, session: Self.session) }
        )
    }

    private static func text(_ text: String) -> FakeFilePreviewSource.Read {
        .content(.text(text, truncated: false, size: Int64(text.utf8.count)))
    }

    /// Polls until `condition` holds; the suite's time limit bounds it.
    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        while !condition(), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// A file of `bytes` read in chunks of the asked length; `version(offset)` is each chunk's version.
    nonisolated static func chunks(_ bytes: [UInt8], version: @escaping @Sendable (Int) -> String = { _ in "v1" }) -> @Sendable (Int, Int) throws -> FileChunk {
        { offset, length in
            let end = min(bytes.count, offset + length)
            let data = offset < end ? Data(bytes[offset ..< end]) : Data()
            return FileChunk(data: data, total: Int64(bytes.count), version: version(offset))
        }
    }

    @Test func readsOnFollowAndAgainOnEachChange() async {
        let source = FakeFilePreviewSource()
        let (changes, feed) = AsyncStream.makeStream(of: FileChange.self)
        source.enqueue(.stream(changes))
        source.enqueue(Self.text("one"))
        let preview = make(source)
        #expect(preview.phase == .loading)
        preview.start()
        await waitUntil { preview.content != nil }
        #expect(preview.content == .text("one", truncated: false, size: 3))
        #expect(preview.phase == .live)
        #expect(preview.revision == 1)
        source.enqueue(Self.text("two"))
        feed.yield(.modified)
        await waitUntil { preview.revision == 2 }
        #expect(preview.content == .text("two", truncated: false, size: 3))
        feed.finish()
        await preview.stop()
    }

    @Test func aDeletedFileKeepsItsLastContentAndARecreatedOneReloads() async {
        let source = FakeFilePreviewSource()
        let (changes, feed) = AsyncStream.makeStream(of: FileChange.self)
        source.enqueue(.stream(changes))
        source.enqueue(Self.text("one"))
        let preview = make(source)
        preview.start()
        await waitUntil { preview.content != nil }
        feed.yield(.deleted)
        await waitUntil { preview.isDeleted }
        #expect(preview.content == .text("one", truncated: false, size: 3))
        #expect(preview.failure == nil)
        // A read that races the deletion answers notFound: still the banner over the last content.
        source.enqueue(.refused(Self.notFound))
        feed.yield(.modified)
        await waitUntil { source.readCalls == 2 }
        #expect(preview.isDeleted)
        #expect(preview.content == .text("one", truncated: false, size: 3))
        source.enqueue(Self.text("again"))
        feed.yield(.created)
        await waitUntil { preview.revision == 2 }
        #expect(!preview.isDeleted)
        #expect(preview.content == .text("again", truncated: false, size: 5))
        feed.finish()
        await preview.stop()
    }

    @Test func aMissingFileIsNotFoundUntilItIsCreated() async {
        let source = FakeFilePreviewSource()
        let (changes, feed) = AsyncStream.makeStream(of: FileChange.self)
        source.enqueue(.stream(changes))
        source.enqueue(.refused(Self.notFound))
        let preview = make(source)
        preview.start()
        await waitUntil { preview.failure != nil }
        #expect(preview.failure?.code == .notFound)
        #expect(!preview.isDeleted)
        #expect(preview.content == nil)
        source.enqueue(Self.text("new"))
        feed.yield(.created)
        await waitUntil { preview.content != nil }
        #expect(preview.failure == nil)
        feed.finish()
        await preview.stop()
    }

    @Test func aRefusedReadDropsTheContent() async {
        let source = FakeFilePreviewSource()
        let (changes, feed) = AsyncStream.makeStream(of: FileChange.self)
        source.enqueue(.stream(changes))
        source.enqueue(Self.text("one"))
        let preview = make(source)
        preview.start()
        await waitUntil { preview.content != nil }
        source.enqueue(.refused(ProtocolError(code: .permissionDenied, message: "denied")))
        feed.yield(.modified)
        await waitUntil { preview.failure != nil }
        #expect(preview.content == nil)
        #expect(preview.failure?.code == .permissionDenied)
        feed.finish()
        await preview.stop()
    }

    @Test func anOversizedImageIsAssembledFromChunksInOrder() async {
        let source = FakeFilePreviewSource()
        source.enqueue(.stream(AsyncStream { _ in }))
        source.enqueue(.content(.oversized(type: "application/pdf", size: 10)))
        let bytes: [UInt8] = Array(0 ..< 10)
        source.setRange(Self.chunks(bytes))
        let preview = make(source, chunk: 4)
        preview.start()
        await waitUntil { preview.content != nil }
        #expect(preview.content == .bytes(Data(bytes), type: "application/pdf", size: 10))
        #expect(source.rangeCalls == [0, 4, 8])
        await preview.stop()
    }

    @Test func aFileChangingMidReadStartsOverFromTheFirstChunk() async {
        let source = FakeFilePreviewSource()
        source.enqueue(.stream(AsyncStream { _ in }))
        source.enqueue(.content(.oversized(type: "image/png", size: 8)))
        // The first pass sees v1 at 0 then v2 at 4 (changed between chunks); the next pass reads v2 throughout.
        let calls = Mutex(0)
        source.setRange { offset, length in
            let call = calls.withLock { value in
                value += 1
                return value
            }
            return try Self.chunks(Array(0 ..< 8)) { _ in call == 1 ? "v1" : "v2" }(offset, length)
        }
        let preview = make(source, chunk: 4)
        preview.start()
        await waitUntil { preview.content != nil }
        #expect(source.rangeCalls == [0, 4, 0, 4])
        #expect(preview.content == .bytes(Data(Array(0 ..< 8)), type: "image/png", size: 8))
        await preview.stop()
    }

    @Test func aFileThatKeepsChangingGivesUp() async {
        let source = FakeFilePreviewSource()
        source.enqueue(.stream(AsyncStream { _ in }))
        source.enqueue(.content(.oversized(type: "image/png", size: 8)))
        let calls = Mutex(0)
        source.setRange { offset, length in
            let call = calls.withLock { value in
                value += 1
                return value
            }
            return try Self.chunks(Array(0 ..< 8)) { _ in "v\(call)" }(offset, length)
        }
        let preview = make(source, chunk: 4)
        preview.start()
        await waitUntil { preview.failure != nil }
        #expect(preview.failure?.message == FilePreviewSession.unstableMessage)
        #expect(source.rangeCalls.count == 2 * (FilePreviewSession.maxChunkRestarts + 1))
        await preview.stop()
    }

    @Test func aShrunkOrOvershootingChunkStartsOver() async throws {
        let source = FakeFilePreviewSource()
        let calls = Mutex(0)
        source.setRange { _, _ in
            let call = calls.withLock { value in
                value += 1
                return value
            }
            // Pass 1: an early empty chunk. Pass 2: more bytes than are left. Pass 3: whole.
            switch call {
            case 1: return FileChunk(data: Data(), total: 4, version: "v")
            case 2: return FileChunk(data: Data(count: 5), total: 4, version: "v")
            default: return FileChunk(data: Data([1, 2, 3, 4]), total: 4, version: "v")
            }
        }
        let data = try await FilePreviewSession.assemble(Self.key, from: source, chunkLength: 4)
        #expect(data == Data([1, 2, 3, 4]))
        #expect(source.rangeCalls == [0, 0, 0])
    }

    @Test func anImageOverTheChunkLimitIsTooLarge() async {
        let source = FakeFilePreviewSource()
        source.enqueue(.stream(AsyncStream { _ in }))
        source.enqueue(.content(.oversized(type: "image/png", size: 70 << 20)))
        source.setRange { _, _ in throw ProtocolError(code: .fileTooLarge, message: "too large") }
        let preview = make(source)
        preview.start()
        await waitUntil { preview.content != nil }
        #expect(preview.content == .tooLarge(size: 70 << 20))
        await preview.stop()
    }

    @Test func aRefusedWatchReadsOnceAndStopsFollowing() async {
        let source = FakeFilePreviewSource()
        source.enqueue(.failure(ProtocolError(code: .invalidRequest, message: "Too many files followed at once")))
        source.enqueue(Self.text("one"))
        let preview = make(source)
        preview.start()
        await waitUntil { preview.content != nil }
        #expect(preview.phase == .notLive("Too many files followed at once"))
        await preview.stop()
        #expect(source.followCalls == 1)
    }

    @Test func aLostConnectionFollowsAgainAfterTheBackoffAndReadsAgain() async {
        let source = FakeFilePreviewSource()
        let clock = ManualClock()
        let (first, feed) = AsyncStream.makeStream(of: FileChange.self)
        source.enqueue(.stream(first))
        source.enqueue(Self.text("one"))
        let preview = make(source, clock: clock)
        preview.start()
        await waitUntil { preview.content != nil }
        source.enqueue(.stream(AsyncStream { _ in }))
        source.enqueue(Self.text("two"))
        feed.finish()
        await clock.waitForSleepers(1)
        #expect(preview.phase == .reconnecting)
        #expect(preview.content == .text("one", truncated: false, size: 3))
        clock.advance(by: Backoff.standard.delay(forAttempt: 1))
        await waitUntil { preview.revision == 2 }
        #expect(preview.phase == .live)
        #expect(preview.content == .text("two", truncated: false, size: 3))
        #expect(source.followCalls == 2)
        await preview.stop()
    }

    @Test func aMissingTopicRejoinsBeforeFollowingAgain() async {
        let source = FakeFilePreviewSource()
        let clock = ManualClock()
        let topics = FakeTopics()
        source.enqueue(.failure(ProtocolError(code: .notSubscribed, message: "Subscribe first")))
        source.enqueue(.stream(AsyncStream { _ in }))
        source.enqueue(Self.text("one"))
        let preview = make(source, clock: clock, topics: topics)
        preview.start()
        await clock.waitForSleepers(1)
        #expect(topics.calls == [.follow(Self.session), .rejoin(Self.session)])
        clock.advance(by: Backoff.standard.delay(forAttempt: 1))
        await waitUntil { preview.content != nil }
        await preview.stop()
        #expect(topics.calls.last == .unfollow(Self.session))
    }

    @Test func stopUnwatchesLeavesTheTopicAndStoresNoLaterRead() async {
        let source = FakeFilePreviewSource()
        let topics = FakeTopics()
        source.enqueue(.stream(AsyncStream { _ in }))
        source.enqueue(Self.text("one"))
        let preview = make(source, topics: topics)
        preview.start()
        await waitUntil { preview.content != nil }
        await preview.stop()
        #expect(source.unwatches == 1)
        #expect(topics.calls == [.follow(Self.session), .unfollow(Self.session)])
        source.enqueue(Self.text("late"))
        // `reload` decides synchronously (`Task.immediate`): after `stop` it reads nothing.
        preview.reload()
        #expect(source.readCalls == 1)
        #expect(preview.content == .text("one", truncated: false, size: 3))
    }

    @Test func reloadReadsAgainAfterAFailure() async {
        let source = FakeFilePreviewSource()
        source.enqueue(.stream(AsyncStream { _ in }))
        source.enqueue(.refused(ProtocolError(code: .internalError, message: "timed out")))
        let preview = make(source)
        preview.start()
        await waitUntil { preview.failure != nil }
        source.enqueue(Self.text("one"))
        preview.reload()
        await waitUntil { preview.content != nil }
        #expect(preview.failure == nil)
        await preview.stop()
    }

    @Test func aFailedFollowRetriesAfterTheBackoffAndALostReadKeepsTheContent() async {
        let source = FakeFilePreviewSource()
        let clock = ManualClock()
        source.enqueue(.networkFailure)
        let (changes, feed) = AsyncStream.makeStream(of: FileChange.self)
        source.enqueue(.stream(changes))
        source.enqueue(Self.text("one"))
        let preview = make(source, clock: clock)
        preview.start()
        await clock.waitForSleepers(1)
        #expect(preview.phase == .reconnecting)
        clock.advance(by: Backoff.standard.delay(forAttempt: 1))
        await waitUntil { preview.content != nil }
        #expect(preview.content?.size == 3)
        source.enqueue(.lost)
        feed.yield(.modified)
        await waitUntil { source.readCalls == 2 }
        // Reads and changes are handled in order: a deletion after the lost read shows over the content it kept.
        feed.yield(.deleted)
        await waitUntil { preview.isDeleted }
        #expect(preview.content == .text("one", truncated: false, size: 3))
        #expect(preview.failure == nil)
        feed.finish()
        await preview.stop()
    }

    @Test func wholeImagesAndBinariesAreStoredAsAnswered() async throws {
        let source = FakeFilePreviewSource()
        source.enqueue(.content(.image(Data([1, 2]), type: "image/png", size: 2)))
        #expect(try await FilePreviewSession.content(Self.key, from: source, chunkLength: 4) == .bytes(Data([1, 2]), type: "image/png", size: 2))
        source.enqueue(.content(.binary(size: 9)))
        let binary = try await FilePreviewSession.content(Self.key, from: source, chunkLength: 4)
        #expect(binary == .binary(size: 9))
        #expect(binary.size == 9)
        #expect(FilePreviewSession.Content.tooLarge(size: 7).size == 7)
        #expect(FilePreviewSession.Content.bytes(Data(), type: "x", size: 5).size == 5)
    }

    @Test func aChunkClaimingAFileOverTheLimitIsTooLarge() async {
        let source = FakeFilePreviewSource()
        source.setRange { _, _ in FileChunk(data: Data([1]), total: Int64(FileChunk.maxFileBytes) + 1, version: "v") }
        await #expect(throws: ProtocolError.self) { _ = try await FilePreviewSession.assemble(Self.key, from: source, chunkLength: 4) }
    }

    /// `stop` cancels a read in flight (a hung request, a long chunked read) instead of waiting it out.
    @Test func stopDuringAHungReadReturns() async {
        let source = FakeFilePreviewSource()
        source.enqueue(.stream(AsyncStream { _ in }))
        source.enqueue(.hang)
        let preview = make(source)
        preview.start()
        await waitUntil { source.readCalls == 1 }
        await preview.stop()
        #expect(source.unwatches == 1)
        #expect(preview.content == nil)
    }

    /// A transient failure (the read deadline, a file that kept changing) keeps the last content; a deletion still shows.
    @Test func aTransientFailureKeepsTheLastContent() async {
        let source = FakeFilePreviewSource()
        let (changes, feed) = AsyncStream.makeStream(of: FileChange.self)
        source.enqueue(.stream(changes))
        source.enqueue(Self.text("one"))
        let preview = make(source)
        preview.start()
        await waitUntil { preview.content != nil }
        source.enqueue(.refused(ProtocolError(code: .internalError, message: FilePreviewSession.unstableMessage)))
        feed.yield(.modified)
        await waitUntil { source.readCalls == 2 }
        feed.yield(.deleted)
        await waitUntil { preview.isDeleted }
        #expect(preview.content == .text("one", truncated: false, size: 3))
        #expect(preview.failure == nil)
        feed.finish()
        await preview.stop()
    }

    /// A refused watch whose one read was lost leaves a failure with Retry, never an endless spinner.
    @Test func aRefusedWatchWhoseReadIsLostOffersRetry() async {
        let source = FakeFilePreviewSource()
        source.enqueue(.failure(ProtocolError(code: .invalidRequest, message: "Too many files followed at once")))
        source.enqueue(.lost)
        let preview = make(source)
        preview.start()
        await waitUntil { preview.failure != nil }
        #expect(preview.content == nil)
        source.enqueue(Self.text("one"))
        preview.reload()
        await waitUntil { preview.content != nil }
        #expect(preview.failure == nil)
        await preview.stop()
    }

    /// `restart` (a session unarchived, its watch ended silently or refused) follows again, keeping the content meanwhile.
    @Test func restartFollowsAgain() async {
        let source = FakeFilePreviewSource()
        source.enqueue(.failure(ProtocolError(code: .invalidRequest, message: "archived")))
        source.enqueue(Self.text("one"))
        let preview = make(source)
        preview.start()
        await waitUntil { preview.content != nil }
        #expect(preview.phase == .notLive("archived"))
        source.enqueue(.stream(AsyncStream { _ in }))
        source.enqueue(Self.text("two"))
        preview.restart()
        #expect(preview.content == .text("one", truncated: false, size: 3))
        await waitUntil { preview.revision == 2 }
        #expect(preview.phase == .live)
        #expect(source.followCalls == 2)
        await preview.stop()
        #expect(source.unwatches == 1)
    }

    @Test func fullBytesReadsEveryChunkOfATruncatedText() async throws {
        let source = FakeFilePreviewSource()
        let bytes = Array("hello world".utf8)
        source.setRange(Self.chunks(bytes))
        let preview = make(source, chunk: 4)
        #expect(try await preview.fullBytes() == Data(bytes))
    }

    @Test func twoViewsOfOneFileShareOneWatchAndTheLastReleaseUnwatches() async {
        let source = FakeFilePreviewSource()
        source.enqueue(.stream(AsyncStream { _ in }))
        source.enqueue(Self.text("one"))
        let registry = FilePreviewRegistry { key in FilePreviewSession(key: key, source: { source }, clock: ManualClock()) }
        let first = registry.acquire(Self.key)
        let second = registry.acquire(Self.key)
        #expect(first === second)
        await waitUntil { first.content != nil }
        registry.release(Self.key)
        #expect(source.unwatches == 0)
        registry.release(Self.key)
        await registry.settle()
        #expect(source.unwatches == 1)
        #expect(source.followCalls == 1)
    }
}
