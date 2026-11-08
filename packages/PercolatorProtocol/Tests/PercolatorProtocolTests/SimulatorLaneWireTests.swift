import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct SimulatorLaneWireTests {
    static let sid: UInt32 = 0x4000_0007

    private func roundTrip(_ message: SimulatorLaneMessage) {
        let frame = message.frame(streamID: Self.sid)
        #expect(frame.kind == .data)
        var decodedID: UInt32 = 0
        #expect(SimulatorLaneMessage(frame: frame, streamID: &decodedID) == message)
        #expect(decodedID == Self.sid)
        let data = TerminalData(frame: frame)
        #expect(data.flatMap { SimulatorLaneMessage(data: $0) } == message)
    }

    private func frame(body: [UInt8], streamID: UInt32 = sid) -> Frame {
        var payload = Data()
        withUnsafeBytes(of: streamID.bigEndian) { payload.append(contentsOf: $0) }
        payload.append(Data(count: 8))
        payload.append(contentsOf: body)
        return Frame(kind: .data, payload: payload)
    }

    private func decode(_ frame: Frame) -> SimulatorLaneMessage? {
        var id: UInt32 = 0
        return SimulatorLaneMessage(frame: frame, streamID: &id)
    }

    @Test func roundTrips() {
        roundTrip(.start(version: 1, epoch: 9, maxLongSide: 1920, codecPrefs: [.hevc, .h264]))
        roundTrip(.config(codec: .hevc, pixelWidth: 1170, pixelHeight: 2532, displayScale: 3, orientationDegrees: 90,
                          epoch: 4, parameterSets: [Data([1, 2, 3]), Data([4, 5])]))
        roundTrip(.frame(seq: 5, keyframe: true, ptsUs: 123_456, payload: Data()))
        roundTrip(.frame(seq: 6, keyframe: false, ptsUs: 1, payload: Data(repeating: 0xAB, count: 100)))
        roundTrip(.ack(epoch: 1, seq: 1, receiptUs: 2))
        roundTrip(.keyframeRequest)
        for reason in [SimulatorLaneStopReason.normal, .superseded, .unsupported, .stalled, .detached] {
            roundTrip(.stop(reason))
        }
    }

    @Test func ackGolden() {
        let frame = SimulatorLaneMessage.ack(epoch: 1, seq: 1, receiptUs: 2).frame(streamID: Self.sid)
        let expected: [UInt8] = [0x40, 0, 0, 7, 0, 0, 0, 0, 0, 0, 0, 0, 0x04, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 2]
        #expect(Array(frame.payload) == expected)
        // Body = epoch u32, seq u32, receiptUs u64: the old epoch-less 12-byte body no longer decodes.
        #expect(decode(Frame(kind: .data, payload: Data(expected))) == .ack(epoch: 1, seq: 1, receiptUs: 2))
        #expect(decode(self.frame(body: [0x04, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 2])) == nil)
    }

    /// Encode-side goldens, computed from the spec layout (TerminalData header, tag u8, big-endian body).
    @Test func encodeGoldens() {
        let header: [UInt8] = [0x40, 0, 0, 7, 0, 0, 0, 0, 0, 0, 0, 0]
        let cases: [(SimulatorLaneMessage, [UInt8])] = [
            // version u8, epoch u32, maxLongSide u16, count u8, codecs (hevc 1, h264 2)
            (.start(version: 1, epoch: 0x0102_0304, maxLongSide: 1920, codecPrefs: [.hevc, .h264]),
             [0x01, 1, 1, 2, 3, 4, 0x07, 0x80, 2, 1, 2]),
            // codec, w u16, h u16, displayScale f32 bits (0.75 = 0x3F400000), orientation u16, epoch u32, count, (len u16 + bytes)
            (.config(codec: .h264, pixelWidth: 1170, pixelHeight: 2532, displayScale: 0.75, orientationDegrees: 90, epoch: 7,
                     parameterSets: [Data([0xAA, 0xBB]), Data([0xCC])]),
             [0x02, 2, 0x04, 0x92, 0x09, 0xE4, 0x3F, 0x40, 0, 0, 0, 0x5A, 0, 0, 0, 7, 2, 0, 2, 0xAA, 0xBB, 0, 1, 0xCC]),
            // seq u32, flags u8 (bit0 keyframe), ptsUs u64, payload
            (.frame(seq: 0x0102_0304, keyframe: true, ptsUs: 0x0102_0304_0506_0708, payload: Data([0xDE, 0xAD])),
             [0x03, 1, 2, 3, 4, 1, 1, 2, 3, 4, 5, 6, 7, 8, 0xDE, 0xAD]),
            (.frame(seq: 9, keyframe: false, ptsUs: 1, payload: Data()), [0x03, 0, 0, 0, 9, 0, 0, 0, 0, 0, 0, 0, 0, 1]),
            (.keyframeRequest, [0x05]),
            (.stop(.stalled), [0x06, 3]),
            (.stop(.detached), [0x06, 4]),
        ]
        for (message, body) in cases {
            #expect(Array(message.frame(streamID: Self.sid).payload) == header + body, "\(message)")
        }
    }

    @Test func rejectsGarbage() {
        #expect(decode(frame(body: [0x04, 0, 0, 0, 1, 0, 0, 0, 1, 0])) == nil)
        #expect(decode(frame(body: [0x7F])) == nil)
        #expect(decode(frame(body: [])) == nil)
        #expect(decode(frame(body: [0x04, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 2], streamID: 0x8000_0007)) == nil)
        #expect(decode(frame(body: [0x04, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 2], streamID: 7)) == nil)
        // config: 1 param set declared with length 200 but 2 bytes present
        let config: [UInt8] = [0x02, 1, 0x04, 0x92, 0x09, 0xC4, 0x3F, 0x80, 0, 0, 0, 0, 0, 0, 0, 1,
                               1, 0, 200, 1, 2]
        #expect(decode(frame(body: config)) == nil)
        var notVideo = Frame(kind: .control, payload: Data(count: 20))
        #expect(decode(notVideo) == nil)
        notVideo.kind = .data
        notVideo.payload = Data(count: 5)
        #expect(decode(notVideo) == nil)
    }

    @Test func streamIDNamespacesAreDisjoint() {
        #expect(PortWire.isPortStream(Self.sid) == false)
        #expect(SimulatorWire.isVideoStream(Self.sid))
        #expect(SimulatorWire.isVideoStream(0x8000_0007) == false)
        #expect(PortWire.isPortStream(0x8000_0007))
        #expect(SimulatorWire.isVideoStream(7) == false)
        #expect(PortWire.isPortStream(7) == false)
    }

    @Test func rejectsTrailingBytes() {
        for message in [SimulatorLaneMessage.ack(epoch: 1, seq: 1, receiptUs: 2), .keyframeRequest] {
            let encoded = Array(message.frame(streamID: Self.sid).payload.dropFirst(12))
            #expect(decode(frame(body: encoded)) == message)
            #expect(decode(frame(body: encoded + [0])) == nil)
        }
    }

    @Test func configWithoutParameterSetsRoundTrips() {
        roundTrip(.config(codec: .h264, pixelWidth: 640, pixelHeight: 480, displayScale: 2, orientationDegrees: 0,
                          epoch: 1, parameterSets: []))
    }

    @Test func unknownBytes() {
        #expect(decode(frame(body: [0x06, 0xEE])) == .stop(.normal))
        // start with codec prefs [hevc, unknown 9, h264]
        let start: [UInt8] = [0x01, 1, 0, 0, 0, 3, 0x07, 0x80, 3, 1, 9, 2]
        #expect(decode(frame(body: start)) == .start(version: 1, epoch: 3, maxLongSide: 1920, codecPrefs: [.hevc, .h264]))
        // config with unknown codec byte
        let config: [UInt8] = [0x02, 9, 0, 1, 0, 1, 0x3F, 0x80, 0, 0, 0, 0, 0, 0, 0, 1, 0]
        #expect(decode(frame(body: config)) == nil)
    }
}
