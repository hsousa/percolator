import Foundation
import Testing
@testable import PercolatorProtocol

@Suite struct FrameTests {
    @Test func encodesLengthKindAndPayload() {
        let data = FrameCodec.encode(Frame(kind: .data, payload: Data([0xAA, 0xBB])))
        #expect(Array(data) == [0x00, 0x00, 0x00, 0x03, 0x01, 0xAA, 0xBB])
    }

    @Test func decodesFramesSplitAcrossChunks() throws {
        let first = FrameCodec.encode(Frame(kind: .control, payload: Data("hello".utf8)))
        let second = FrameCodec.encode(Frame(kind: .data, payload: Data([1, 2, 3])))
        let stream = first + second
        var decoder = FrameDecoder()
        var frames: [Frame] = []
        for byte in stream {
            frames += try decoder.append(Data([byte]))
        }
        #expect(frames == [Frame(kind: .control, payload: Data("hello".utf8)), Frame(kind: .data, payload: Data([1, 2, 3]))])
    }

    @Test func decodesMultipleFramesInOneChunk() throws {
        let stream = FrameCodec.encode(Frame(kind: .data, payload: Data([1]))) + FrameCodec.encode(Frame(kind: .data, payload: Data([2])))
        var decoder = FrameDecoder()
        #expect(try decoder.append(stream).count == 2)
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
}
