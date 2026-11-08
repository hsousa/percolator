import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct UploadChunkTests {
    @Test func headerIsPinned() {
        let frame = UploadChunk(uploadID: 1, offset: 0x0102_0304_0506_0708, bytes: Data([0xAA])).frame()
        #expect(frame.kind == .upload)
        #expect(Array(frame.payload) == [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8, 0xAA])
    }

    @Test func roundTrips() {
        let chunk = UploadChunk(uploadID: 0xFFFF_FFFF, offset: 1 << 40, bytes: Data(repeating: 7, count: 1000))
        #expect(UploadChunk(frame: chunk.frame()) == chunk)
    }

    @Test func emptyBytesAreAllowed() {
        let chunk = UploadChunk(uploadID: 3, offset: 0, bytes: Data())
        #expect(UploadChunk(frame: chunk.frame()) == chunk)
    }

    @Test func shortPayloadWrongKindAndOversizeAreRejected() {
        #expect(UploadChunk(frame: Frame(kind: .upload, payload: Data(count: 11))) == nil)
        #expect(UploadChunk(frame: Frame(kind: .data, payload: Data(count: 20))) == nil)
        #expect(UploadChunk(frame: Frame(kind: .upload, payload: Data(count: 12 + AttachmentLimits.chunkBytes + 1))) == nil)
        #expect(UploadChunk(frame: Frame(kind: .upload, payload: Data(count: 12 + AttachmentLimits.chunkBytes))) != nil)
    }

    @Test func parsedBytesHaveZeroBasedIndices() {
        let payload = Data([9, 9] + [0, 0, 0, 2] + [0, 0, 0, 0, 0, 0, 0, 5] + [42]).dropFirst(2)
        let chunk = UploadChunk(frame: Frame(kind: .upload, payload: payload))
        #expect(chunk?.uploadID == 2)
        #expect(chunk?.offset == 5)
        #expect(chunk?.bytes.startIndex == 0)
        #expect(chunk?.bytes.first == 42)
    }

    @Test func frameDecoderAcceptsKindTwo() throws {
        var decoder = FrameDecoder()
        let encoded = try FrameCodec.encode(UploadChunk(uploadID: 1, offset: 0, bytes: Data([1])).frame())
        #expect(try decoder.append(encoded).first?.kind == .upload)
    }
}
