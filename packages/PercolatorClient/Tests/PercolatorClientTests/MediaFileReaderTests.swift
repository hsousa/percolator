import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// #1572: a preview's media content and the ranged reads a player makes of it.
@MainActor @Suite(.timeLimit(.minutes(1))) struct MediaFileReaderTests {
    static let key = FilePreviewKey(session: SessionID(host: HostID(rawValue: "h"), local: "s"), path: "a.mp4")
    nonisolated static let bytes: [UInt8] = Array(0 ..< 10)
    static let file = MediaFile(type: "video/mp4", size: 10, version: "v1")

    private func reader(
        _ source: FakeFilePreviewSource?, file: MediaFile = file, clock: ManualClock = ManualClock(), piece: Int = 4
    ) -> MediaFileReader {
        MediaFileReader(key: Self.key, file: file, backoff: .standard, clock: clock, pieceLength: piece, link: MediaReadLink { source })
    }

    private func read(_ reader: MediaFileReader, _ range: Range<Int64>) async throws -> [Data] {
        var pieces: [Data] = []
        try await reader.read(range) { pieces.append($0) }
        return pieces
    }

    @Test func aRangeComesInOrderedPiecesCutToTheFile() async throws {
        let source = FakeFilePreviewSource()
        source.setRange(FilePreviewSessionTests.chunks(Self.bytes))
        #expect(try await read(reader(source), 3 ..< 99) == [Data([3, 4, 5, 6]), Data([7, 8, 9])])
        #expect(source.rangeCalls == [3, 7])
        #expect(try await read(reader(source), 10 ..< 20).isEmpty)
        #expect(source.rangeCalls == [3, 7])
    }

    @Test func anotherVersionOrSizeOrAnEmptyPieceIsAChangedFile() async {
        let source = FakeFilePreviewSource()
        source.setRange(FilePreviewSessionTests.chunks(Self.bytes) { $0 == 0 ? "v1" : "v2" })
        await #expect(throws: MediaFileReader.Changed()) { _ = try await self.read(self.reader(source), 0 ..< 10) }
        #expect(source.rangeCalls == [0, 4])
        source.setRange { _, _ in FileChunk(data: Data([1]), total: 11, version: "v1") }
        await #expect(throws: MediaFileReader.Changed()) { _ = try await self.read(self.reader(source), 0 ..< 10) }
        source.setRange { _, _ in FileChunk(data: Data(), total: 10, version: "v1") }
        await #expect(throws: MediaFileReader.Changed()) { _ = try await self.read(self.reader(source), 0 ..< 10) }
    }

    @Test func aLostConnectionAndAnUnjoinedTopicAreWaitedOut() async throws {
        let source = FakeFilePreviewSource()
        let calls = Mutex(0)
        source.setRange { offset, length in
            let call = calls.withLock { value in
                value += 1
                return value
            }
            if call == 1 { throw ClientError.connectionClosed }
            if call == 2 { throw URLError(.networkConnectionLost) }
            if call == 3 { throw ProtocolError(code: .notSubscribed, message: "join first") }
            return try FilePreviewSessionTests.chunks(Self.bytes)(offset, length)
        }
        let clock = ManualClock()
        let reader = reader(source, clock: clock)
        let task = Task { try await self.read(reader, 0 ..< 4) }
        for _ in 0 ..< 3 {
            await clock.waitForSleepers()
            clock.advance(by: .seconds(10))
        }
        #expect(try await task.value == [Data([0, 1, 2, 3])])
    }

    @Test func refusalsEndTheReadTransientOnesOnlyWhenRepeated() async {
        let source = FakeFilePreviewSource()
        let gone = ProtocolError(code: .notFound, message: "gone")
        source.setRange { _, _ in throw gone }
        await #expect(throws: gone) { _ = try await self.read(self.reader(source), 0 ..< 4) }
        #expect(source.rangeCalls == [0])

        let slow = ProtocolError(code: .internalError, message: "timed out")
        source.setRange { _, _ in throw slow }
        let clock = ManualClock()
        let reader = reader(source, clock: clock)
        let task = Task { try await self.read(reader, 0 ..< 4) }
        for _ in 1 ..< MediaFileReader.maxRefusals {
            await clock.waitForSleepers()
            clock.advance(by: .seconds(10))
        }
        await #expect(throws: slow) { _ = try await task.value }
        #expect(source.rangeCalls.count == 1 + MediaFileReader.maxRefusals)
    }

    /// A main thread waiting for a player's bytes gets them: pieces ask the main actor for nothing once connected.
    @Test func aConnectedReadNeedsNoMainActor() async throws {
        let source = FakeFilePreviewSource()
        source.setRange(FilePreviewSessionTests.chunks(Self.bytes))
        let asked = Mutex(0)
        let link = MediaReadLink {
            asked.withLock { $0 += 1 }
            return source
        }
        link.refresh()
        let reader = MediaFileReader(key: Self.key, file: Self.file, backoff: .standard, clock: ManualClock(), pieceLength: 4, link: link)
        #expect(try await read(reader, 0 ..< 10).count == 3)
        #expect(asked.withLock { $0 } == 1)
        link.lost()
        #expect(try await read(reader, 0 ..< 4).count == 1)
        #expect(asked.withLock { $0 } == 2)
    }

    @Test func rereadingSaysWhetherAnotherVersionCame() async {
        let source = FakeFilePreviewSource()
        source.enqueue(.stream(AsyncStream { _ in }))
        source.enqueue(.content(.media(type: "video/mp4", size: 10, version: "v1")))
        let preview = FilePreviewSession(key: Self.key, source: { source }, clock: ManualClock())
        preview.start()
        await waitUntil { preview.content != nil }
        source.enqueue(.refused(ProtocolError(code: .internalError, message: "timed out")))
        #expect(await !preview.rereadMedia(after: Self.file))
        source.enqueue(.content(.media(type: "video/mp4", size: 11, version: "v2")))
        #expect(await preview.rereadMedia(after: Self.file))
        #expect(preview.content == .media(MediaFile(type: "video/mp4", size: 11, version: "v2")))
        await preview.stop()
    }

    @Test func aCancelledReadAsksNothingMore() async {
        let source = FakeFilePreviewSource()
        source.setRange(FilePreviewSessionTests.chunks(Self.bytes))
        let reader = reader(source)
        let task = Task {
            try await reader.read(0 ..< 10) { _ in withUnsafeCurrentTask { $0?.cancel() } }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(source.rangeCalls == [0])
    }

    /// The preview answers media without reading its bytes; its reader ends with the preview.
    @Test func aPreviewsMediaIsReadOnlyThroughItsReader() async throws {
        let source = FakeFilePreviewSource()
        source.enqueue(.stream(AsyncStream { _ in }))
        source.enqueue(.content(.media(type: "video/mp4", size: 10, version: "v1")))
        source.setRange(FilePreviewSessionTests.chunks(Self.bytes))
        let preview = FilePreviewSession(key: Self.key, source: { source }, clock: ManualClock())
        preview.start()
        await waitUntil { preview.content != nil }
        #expect(preview.content == .media(Self.file))
        #expect(preview.content?.size == 10)
        #expect(source.rangeCalls.isEmpty)
        let reader = preview.mediaReader(for: Self.file)
        #expect(try await read(reader, 0 ..< 10) == [Data(Self.bytes)])
        await preview.stop()
        await #expect(throws: CancellationError.self) { _ = try await self.read(reader, 0 ..< 10) }
    }
}
