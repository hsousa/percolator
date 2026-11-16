import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct FrameTests {
    /// #647: `frame()`/`init(frame:)` share one encoder and decoder; concurrent use matches a fresh `PercolatorJSON` coder.
    @Test func sharedFrameCodersMatchFreshOnesUnderConcurrency() async throws {
        let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
        let envelopes = (0 ..< 64).map { n in
            Envelope.stream(AgentStreamEvent(agentID: agent, seq: UInt64(n), event: .blockDelta(
                BlockDelta(messageID: "m\(n)", index: n, kind: .text, text: String(repeating: "é/", count: n)))))
        }
        let expected = try envelopes.map { try PercolatorJSON.encoder().encode($0) }
        let payloads = try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            for (offset, envelope) in envelopes.enumerated() {
                group.addTask { (offset, try envelope.frame().payload) }
            }
            var payloads = [Data](repeating: Data(), count: envelopes.count)
            for try await (offset, payload) in group { payloads[offset] = payload }
            return payloads
        }
        #expect(payloads == expected)
        let decoded = try await withThrowingTaskGroup(of: (Int, Envelope, EnvelopeHeader?).self) { group in
            for (offset, payload) in expected.enumerated() {
                let frame = Frame(kind: .control, payload: payload)
                group.addTask { (offset, try Envelope(frame: frame), EnvelopeHeader(frame: frame)) }
            }
            var decoded = [(Envelope, EnvelopeHeader?)?](repeating: nil, count: expected.count)
            for try await (offset, envelope, header) in group { decoded[offset] = (envelope, header) }
            return decoded
        }
        #expect(decoded.map { $0?.0 } == envelopes)
        #expect(decoded.allSatisfy { $0?.1?.type == "stream" && $0?.1?.id == nil })
    }

    @Test func encodesLengthKindAndPayload() throws {
        let data = try FrameCodec.encode(Frame(kind: .data, payload: Data([0xAA, 0xBB])))
        #expect(Array(data) == [0x00, 0x00, 0x00, 0x03, 0x01, 0xAA, 0xBB])
    }

    @Test func decodesFramesSplitAcrossChunks() throws {
        let first = try FrameCodec.encode(Frame(kind: .control, payload: Data("hello".utf8)))
        let second = try FrameCodec.encode(Frame(kind: .data, payload: Data([1, 2, 3])))
        let stream = first + second
        var decoder = FrameDecoder()
        var frames: [Frame] = []
        for byte in stream {
            frames += try decoder.append(Data([byte]))
        }
        #expect(frames == [Frame(kind: .control, payload: Data("hello".utf8)), Frame(kind: .data, payload: Data([1, 2, 3]))])
    }

    @Test func decodesMultipleFramesInOneChunk() throws {
        let stream = try FrameCodec.encode(Frame(kind: .data, payload: Data([1]))) + FrameCodec.encode(Frame(kind: .data, payload: Data([2])))
        var decoder = FrameDecoder()
        #expect(try decoder.append(stream).count == 2)
    }

    @Test func largestFrameRoundTrips() throws {
        let payload = Data(count: FrameCodec.maxFrameLength - 1)
        let frame = Frame(kind: .data, payload: payload)
        #expect(FrameCodec.fits(frame))
        var decoder = FrameDecoder()
        #expect(try decoder.append(try FrameCodec.encode(frame)) == [frame])
    }

    @Test func encodingAnOversizedFrameThrows() {
        let frame = Frame(kind: .data, payload: Data(count: FrameCodec.maxFrameLength))
        #expect(!FrameCodec.fits(frame))
        #expect(throws: FrameError.frameTooLarge(FrameCodec.maxFrameLength + 1)) { try FrameCodec.encode(frame) }
    }

    @Test func rejectsZeroLength() {
        var decoder = FrameDecoder()
        #expect(throws: FrameError.emptyFrame) { try decoder.append(Data([0, 0, 0, 0])) }
    }

    @Test func rejectsOversizedFrame() {
        var decoder = FrameDecoder()
        #expect(throws: FrameError.frameTooLarge(0x7FFF_FFFF)) { try decoder.append(Data([0x7F, 0xFF, 0xFF, 0xFF])) }
    }

    @Test func rejectsUnknownKind() {
        var decoder = FrameDecoder()
        #expect(throws: FrameError.unknownKind(9)) { try decoder.append(Data([0, 0, 0, 1, 9])) }
    }

    @Test func envelopeRoundTripsThroughFrame() throws {
        let envelope = Envelope.request(id: 4, .projectAdd(ProjectAddParams(path: "/tmp/x")))
        let frame = try envelope.frame()
        #expect(frame.kind == .control)
        #expect(try Envelope(frame: frame) == envelope)
    }

    @Test func dataFrameIsNotAnEnvelope() {
        #expect(throws: FrameError.unexpectedKind(.data)) { try Envelope(frame: Frame(kind: .data, payload: Data())) }
    }

    @Test func decodesEverySplitPointOfTwoFrames() throws {
        let frames = [Frame(kind: .control, payload: Data("hello".utf8)), Frame(kind: .data, payload: Data(repeating: 7, count: 300))]
        let wire = try frames.reduce(into: Data()) { $0.append(try FrameCodec.encode($1)) }
        for split in 0 ... wire.count {
            var decoder = FrameDecoder()
            let decoded = try decoder.append(wire.prefix(split)) + decoder.append(wire.dropFirst(split))
            #expect(decoded == frames)
            #expect(decoder.bufferedByteCount == 0)
        }
    }

    @Test func decodesALargeBatchInOneChunkInOrder() throws {
        var wire = Data()
        for i in 0 ..< 50_000 { wire.append(try FrameCodec.encode(Frame(kind: .data, payload: Data([UInt8(i % 251)])))) }
        var decoder = FrameDecoder()
        let decoded = try decoder.append(wire)
        #expect(decoded.count == 50_000)
        #expect(decoded[49_999].payload == Data([UInt8(49_999 % 251)]))
        #expect(decoder.bufferedByteCount == 0)
    }

    @Test func keepsAPartialFrameAcrossCompaction() throws {
        var decoder = FrameDecoder()
        let big = Frame(kind: .data, payload: Data(repeating: 1, count: 200_000))
        let small = Frame(kind: .data, payload: Data([9]))
        let wire = try FrameCodec.encode(big) + FrameCodec.encode(small) + FrameCodec.encode(big)
        let cut = wire.count - 1000
        let first = try decoder.append(wire.prefix(cut))
        #expect(first == [big, small])
        #expect(decoder.bufferedByteCount == cut - (try FrameCodec.encode(big).count + FrameCodec.encode(small).count))
        // The consumed prefix (>= 64 KiB and >= half the buffer) was dropped in bulk.
        #expect(decoder.readIndex == 0)
        #expect(decoder.bufferCount == decoder.bufferedByteCount)
        #expect(try decoder.append(wire.dropFirst(cut)) == [big])
    }

    @Test func doesNotCompactBelowTheThreshold() throws {
        var decoder = FrameDecoder()
        let frame = Frame(kind: .data, payload: Data(repeating: 1, count: 10_000))
        let wire = try FrameCodec.encode(frame) + FrameCodec.encode(frame)
        // One full frame plus all but the last byte of the second: consumed prefix is far below 64 KiB.
        #expect(try decoder.append(wire.dropLast()) == [frame])
        #expect(decoder.readIndex > 0)
        #expect(decoder.bufferCount == decoder.readIndex + decoder.bufferedByteCount)
        #expect(try decoder.append(wire.suffix(1)) == [frame])
        #expect(decoder.readIndex == 0)
        #expect(decoder.bufferedByteCount == 0)
    }

    @Test func doesNotCompactWhenConsumedPrefixIsUnderHalfTheBuffer() throws {
        var decoder = FrameDecoder()
        let first = Frame(kind: .data, payload: Data(repeating: 1, count: 100_000))
        let second = Frame(kind: .data, payload: Data(repeating: 1, count: 300_000))
        let wire = try FrameCodec.encode(first) + FrameCodec.encode(second)
        // Consumed prefix >= 64 KiB but < half of the buffer: no compaction yet.
        #expect(try decoder.append(wire.dropLast()) == [first])
        #expect(decoder.readIndex > 0)
        #expect(try decoder.append(wire.suffix(1)) == [second])
        #expect(decoder.readIndex == 0)
    }

    @Test func dropsCapacityOfAHugeFrameAfterDrain() throws {
        var decoder = FrameDecoder()
        let huge = Frame(kind: .data, payload: Data(repeating: 2, count: 2 << 20))
        #expect(try decoder.append(FrameCodec.encode(huge)) == [huge])
        #expect(decoder.bufferedByteCount == 0)
        #expect(decoder.bufferCapacity <= 1 << 20)
    }

    @Test func keepsCapacityOfSmallFramesAfterDrain() throws {
        var decoder = FrameDecoder()
        let frame = Frame(kind: .data, payload: Data(repeating: 2, count: 1000))
        let wire = try FrameCodec.encode(frame)
        #expect(try decoder.append(wire) == [frame])
        #expect(decoder.bufferedByteCount == 0)
        #expect(decoder.bufferCapacity >= wire.count)
    }

    @Test func badHeaderAfterValidFramesLosesThemAndStaysFailed() throws {
        var decoder = FrameDecoder()
        let good = Frame(kind: .data, payload: Data([1, 2, 3]))
        let wire = try FrameCodec.encode(good) + FrameCodec.encode(good) + Data([0, 0, 0, 0])
        // Pinned current behaviour: the throw discards the frames decoded earlier in the same append
        // (callers treat a decode error as fatal for the connection)...
        #expect(throws: FrameError.emptyFrame) { try decoder.append(wire) }
        // ...the good frames are consumed, the bad header stays buffered...
        #expect(decoder.bufferedByteCount == 4)
        // ...and the decoder is poisoned: every later append hits the same header again.
        #expect(throws: FrameError.emptyFrame) { try decoder.append(try FrameCodec.encode(good)) }
        #expect(decoder.bufferedByteCount == 4 + (try FrameCodec.encode(good).count))
    }

    @Test func bodyCodecRoundTripsAndRejectsBadInput() throws {
        let frame = Frame(kind: .data, payload: Data([1, 2, 3]))
        #expect(try FrameCodec.decodeBody(FrameCodec.encodeBody(frame)) == frame)
        #expect(try FrameCodec.decodeBody(FrameCodec.encodeBody(Frame(kind: .control, payload: Data()))) == Frame(kind: .control, payload: Data()))
        #expect(throws: FrameError.emptyFrame) { try FrameCodec.decodeBody(Data()) }
        #expect(throws: FrameError.unknownKind(9)) { try FrameCodec.decodeBody(Data([9, 1])) }
        #expect(throws: FrameError.frameTooLarge(FrameCodec.maxFrameLength + 1)) { try FrameCodec.decodeBody(Data(count: FrameCodec.maxFrameLength + 1)) }
        #expect(throws: FrameError.frameTooLarge(FrameCodec.maxFrameLength + 1)) {
            try FrameCodec.encodeBody(Frame(kind: .data, payload: Data(count: FrameCodec.maxFrameLength)))
        }
    }
}
