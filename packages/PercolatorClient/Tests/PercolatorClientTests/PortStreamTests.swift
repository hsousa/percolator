import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct PortStreamTests {
    private let id: UInt32 = 0x8000_0007

    private func stream(window: Int = 64 * 1024, sent: Locked<[TerminalData]> = Locked([]), closes: Locked<Int> = Locked(0)) -> PortStream {
        PortStream(
            streamID: id, window: window,
            sendFrame: { frame in if let data = TerminalData(frame: frame) { sent.withLock { $0.append(data) } } },
            requestClose: { _ in closes.withLock { $0 += 1 } }
        )
    }

    @Test func chunksReadInArrivalOrderThenNilAfterEOF() async {
        let s = stream()
        s.receive(TerminalData(streamID: id, offset: 0, bytes: Data("a".utf8)))
        s.receive(TerminalData(streamID: id, offset: 0, bytes: Data("b".utf8)))
        s.end(.eof)
        var got = ""
        for await chunk in s { got += String(decoding: chunk, as: UTF8.self) }
        #expect(got == "ab")
        #expect(s.endReason == .eof)
    }

    @Test func aWaitingReaderIsHandedTheNextChunk() async {
        let s = stream()
        let first = Task {
            var it = s.makeAsyncIterator()
            return await it.next()
        }
        try? await Task.sleep(for: .milliseconds(50))
        s.receive(TerminalData(streamID: id, offset: 0, bytes: Data("x".utf8)))
        #expect(await first.value == Data("x".utf8))
    }

    /// Edge: more unread bytes than window + one chunk is a protocol breach: only this stream ends, `limit`.
    @Test func receivingPastTheWindowEndsTheStreamWithLimit() {
        let s = stream(window: 1024)
        var accepted = true
        for _ in 0..<(1024 / 100 + 1 + PortWire.maxChunk / 100 + 2) where accepted {
            accepted = s.receive(TerminalData(streamID: id, offset: 0, bytes: Data(count: 100)))
        }
        #expect(!accepted)
        #expect(s.endReason == .limit)
    }

    /// Edge: an empty-payload frame is an ack, never a chunk (the reader doesn't see an empty `Data`).
    @Test func anEmptyFrameIsAnAckNotAChunk() async {
        let s = stream()
        s.receive(TerminalData(streamID: id, offset: 5, bytes: Data()))
        s.end(.eof)
        var count = 0
        for await _ in s { count += 1 }
        #expect(count == 0)
    }

    @Test func writeSuspendsWhenAWindowIsUnackedAndResumesOnAck() async throws {
        let sent = Locked<[TerminalData]>([])
        let s = stream(window: 64 * 1024, sent: sent)
        let writer = Task { try await s.write(Data(count: 3 * 64 * 1024)) }
        #expect(await pollUntil { sent.withLock { $0.reduce(0) { $0 + $1.bytes.count } } == 64 * 1024 })
        try await Task.sleep(for: .milliseconds(100))
        #expect(sent.withLock { $0.reduce(0) { $0 + $1.bytes.count } } == 64 * 1024)
        s.receive(TerminalData(streamID: id, offset: 64 * 1024, bytes: Data()))
        #expect(await pollUntil { sent.withLock { $0.reduce(0) { $0 + $1.bytes.count } } == 128 * 1024 })
        s.receive(TerminalData(streamID: id, offset: 128 * 1024, bytes: Data()))
        try await writer.value
        #expect(sent.withLock { $0.reduce(0) { $0 + $1.bytes.count } } == 3 * 64 * 1024)
    }

    /// Edge: an ack beyond what was sent is clamped, so it can't open the window ahead of the bytes.
    @Test func anAckBeyondWhatWasSentIsClamped() async throws {
        let sent = Locked<[TerminalData]>([])
        let s = stream(window: 64 * 1024, sent: sent)
        let writer = Task { try await s.write(Data(count: 2 * 64 * 1024)) }
        #expect(await pollUntil { sent.withLock { $0.reduce(0) { $0 + $1.bytes.count } } == 64 * 1024 })
        s.receive(TerminalData(streamID: id, offset: .max, bytes: Data()))
        try await writer.value
        #expect(sent.withLock { $0.reduce(0) { $0 + $1.bytes.count } } == 2 * 64 * 1024)
    }

    /// Edge: written frames never exceed the chunk bound and carry the consumed total as their ack.
    @Test func writtenFramesAreChunkBoundedAndPiggybackTheAck() async throws {
        let sent = Locked<[TerminalData]>([])
        let s = PortStream(streamID: id, window: 4 * PortWire.maxChunk, sendFrame: { frame in
            if let data = TerminalData(frame: frame) { sent.withLock { $0.append(data) } }
        }, requestClose: { _ in })
        try await s.write(Data(count: 2 * PortWire.maxChunk + 10))
        #expect(sent.withLock { $0.map(\.bytes.count) } == [PortWire.maxChunk, PortWire.maxChunk, 10])
    }

    @Test func closeEndsReadsFailsWritesAndRequestsCloseOnce() async {
        let closes = Locked(0)
        let s = stream(closes: closes)
        await s.close()
        await s.close()
        #expect(closes.withLock { $0 } == 1)
        #expect(s.endReason == .closedLocally)
        var any = false
        for await _ in s { any = true }
        #expect(!any)
        await #expect(throws: PortStreamError.ended(.closedLocally)) { try await s.write(Data("x".utf8)) }
    }

    /// Edge: a stream the daemon already ended is not closed again over the wire.
    @Test func closingAnAlreadyEndedStreamSendsNothing() async {
        let closes = Locked(0)
        let s = stream(closes: closes)
        s.end(.eof)
        await s.close()
        #expect(closes.withLock { $0 } == 0)
    }

    /// Edge: a writer parked on a full window is woken with an error when the stream ends.
    @Test func aParkedWriterThrowsWhenTheStreamEnds() async throws {
        let sent = Locked<[TerminalData]>([])
        let s = stream(window: 1024, sent: sent)
        let writer = Task { try await s.write(Data(count: 4096)) }
        #expect(await pollUntil { sent.withLock { $0.reduce(0) { $0 + $1.bytes.count } } == 1024 })
        s.end(.error)
        await #expect(throws: PortStreamError.ended(.error)) { try await writer.value }
    }

    /// Edge: bytes received before an EOF are still readable after it (the notice follows the data).
    @Test func eofKeepsWhatAlreadyArrived() async {
        let s = stream()
        s.receive(TerminalData(streamID: id, offset: 0, bytes: Data("tail".utf8)))
        s.end(.eof)
        var it = s.makeAsyncIterator()
        #expect(await it.next() == Data("tail".utf8))
        #expect(await it.next() == nil)
    }

    @Test func readingAWindowQuarterAcksTheConsumedTotal() async {
        let sent = Locked<[TerminalData]>([])
        let s = stream(window: 64 * 1024, sent: sent)
        let step = 16 * 1024
        for _ in 0..<4 { s.receive(TerminalData(streamID: id, offset: 0, bytes: Data(count: step))) }
        var it = s.makeAsyncIterator()
        for _ in 0..<4 { _ = await it.next() }
        s.end(.eof)
        _ = await it.next()
        let acks = sent.withLock { $0.filter { $0.bytes.isEmpty }.map(\.offset) }
        // The 64K ack is suppressed: the stream ended before the reader asked again.
        #expect(acks == [UInt64(step), UInt64(2 * step), UInt64(3 * step)])
    }

    /// Edge: acks arriving out of order keep the maximum; a stale one never shrinks the window.
    @Test func aStaleAckNeverShrinksTheWindow() async throws {
        let window = 64 * 1024
        let sent = Locked<[TerminalData]>([])
        let s = stream(window: window, sent: sent)
        let upstream: @Sendable () -> Int = { sent.withLock { $0.reduce(0) { $0 + $1.bytes.count } } }
        let writer = Task { try await s.write(Data(count: 2 * window)) }
        #expect(await pollUntil { upstream() == window })
        s.receive(TerminalData(streamID: id, offset: UInt64(window), bytes: Data()))
        try await writer.value
        #expect(upstream() == 2 * window)
        s.receive(TerminalData(streamID: id, offset: UInt64(window + window / 2), bytes: Data()))
        s.receive(TerminalData(streamID: id, offset: UInt64(window), bytes: Data()))   // stale
        let more = Task { try await s.write(Data(count: window / 4)) }
        #expect(await pollUntil { upstream() == 2 * window + window / 4 })
        // Ends the stream so a regression fails the expectation above instead of hanging on a parked writer.
        s.end(.closedLocally)
        _ = try? await more.value
    }

    /// A send failure reads the same for a writer whether it fails mid-write or was parked: the stream ended.
    @Test func aFailedSendEndsTheStreamAndThrowsEndedConnectionLost() async {
        let s = PortStream(
            streamID: id, window: 1024,
            sendFrame: { _ in throw ClientError.connectionClosed }, requestClose: { _ in }
        )
        await #expect(throws: PortStreamError.ended(.connectionLost)) { try await s.write(Data("x".utf8)) }
        #expect(s.endReason == .connectionLost)
        await #expect(throws: PortStreamError.ended(.connectionLost)) { try await s.write(Data("y".utf8)) }
    }

    /// A cancelled send keeps its CancellationError (the caller's own cancellation is not a lost connection report).
    @Test func aCancelledSendStaysACancellation() async {
        let s = PortStream(
            streamID: id, window: 1024,
            sendFrame: { _ in throw CancellationError() }, requestClose: { _ in }
        )
        await #expect(throws: CancellationError.self) { try await s.write(Data("x".utf8)) }
    }

    /// Edge: a reader parked in `next()` returns nil when the stream ends (it ignores cancellation, only an end wakes it).
    @Test func aParkedReaderIsWokenByTheStreamEnding() async {
        let s = stream()
        let results = await parkReader(on: s)
        #expect(results.withLock { $0.isEmpty })
        s.end(.eof)
        #expect(await pollUntil { results.withLock { $0.count } == 1 })
        #expect(results.withLock { $0 } == [nil])
        #expect(s.endReason == .eof)
    }

    @Test func aParkedReaderIsWokenByClose() async {
        let closes = Locked(0)
        let s = stream(closes: closes)
        let results = await parkReader(on: s)
        await s.close()
        #expect(await pollUntil { results.withLock { $0.count } == 1 })
        #expect(results.withLock { $0 } == [nil])
        #expect(s.endReason == .closedLocally)
        #expect(closes.withLock { $0 } == 1)
    }
}
