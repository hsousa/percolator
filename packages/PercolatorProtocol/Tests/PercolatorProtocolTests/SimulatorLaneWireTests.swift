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

    /// v219 (#1521): exact bytes both ways; a short or empty piece, or one past its count, is no message.
    @Test func stillAndContentGoldens() {
        let chunk = LaneStillChunk(epoch: 2, content: 0x0102_0304, index: 1, count: 3, width: 640, height: 480, bytes: Data([9, 8]))
        let still: [UInt8] = [7, 0, 0, 0, 2, 1, 2, 3, 4, 0, 1, 0, 3, 2, 0x80, 1, 0xE0, 9, 8]
        #expect(SimulatorLaneMessage.still(chunk).frame(streamID: Self.sid) == frame(body: still))
        #expect(decode(frame(body: still)) == .still(chunk))
        for length in 1 ..< 18 { #expect(decode(frame(body: Array(still.prefix(length)))) == nil, "\(length) bytes") }
        var bad = still
        bad[10] = 3  // index == count
        #expect(decode(frame(body: bad)) == nil)
        bad = still
        bad.replaceSubrange(13 ... 14, with: [0, 0])  // no width
        #expect(decode(frame(body: bad)) == nil)

        let ack: [UInt8] = [8, 0, 0, 0, 2, 1, 2, 3, 4, 0, 1]
        #expect(SimulatorLaneMessage.stillAck(epoch: 2, content: 0x0102_0304, index: 1).frame(streamID: Self.sid) == frame(body: ack))
        #expect(decode(frame(body: ack)) == .stillAck(epoch: 2, content: 0x0102_0304, index: 1))
        #expect(decode(frame(body: ack + [0])) == nil)
        #expect(decode(frame(body: Array(ack.dropLast()))) == nil)

        let shown: [UInt8] = [3, 0, 0, 0, 5, 0x11, 0, 0, 0, 0, 0, 0, 0, 7, 1, 2, 3, 4, 0xAB]
        let message = SimulatorLaneMessage.frame(seq: 5, keyframe: true, ptsUs: 7, payload: Data([0xAB]), content: 0x0102_0304)
        #expect(message.frame(streamID: Self.sid) == frame(body: shown))
        #expect(decode(frame(body: shown)) == message)
        #expect(decode(frame(body: Array(shown.prefix(17)))) == nil)
        // Without a content id the bytes are the older ones.
        #expect(SimulatorLaneMessage.frame(seq: 5, keyframe: true, ptsUs: 7, payload: Data([0xAB])).frame(streamID: Self.sid)
            == frame(body: [3, 0, 0, 0, 5, 1, 0, 0, 0, 0, 0, 0, 0, 7, 0xAB]))
        roundTrip(.frame(seq: 1, keyframe: false, ptsUs: 1, payload: Data([1]), refresh: true, region: LaneRegion(x: 1, y: 2, w: 3, h: 4),
                         content: .max))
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
        #expect(TerminalData.isReservedStream(Self.sid) == false)
        #expect(SimulatorWire.isVideoStream(Self.sid))
        #expect(SimulatorWire.isVideoStream(0x8000_0007) == false)
        #expect(TerminalData.isReservedStream(0x8000_0007))
        #expect(SimulatorWire.isVideoStream(7) == false)
        #expect(TerminalData.isReservedStream(7) == false)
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

    @Test func frameFlagsRoundTripAndGolden() {
        roundTrip(.frame(seq: 2, keyframe: false, ptsUs: 3, payload: Data([9]), refresh: true))
        roundTrip(.frame(seq: 2, keyframe: true, ptsUs: 3, payload: Data([9, 8]),
                         region: LaneRegion(x: 1, y: 2, w: 0xFFFF, h: 0x8000)))
        let header: [UInt8] = [0x40, 0, 0, 7, 0, 0, 0, 0, 0, 0, 0, 0]
        // tag 3, seq u32, flags u8 (bit0 key, bit1 refresh, bit3 region), pts u64, [region 4 x u16], payload
        let refresh = SimulatorLaneMessage.frame(seq: 1, keyframe: false, ptsUs: 2, payload: Data([0xAA]), refresh: true)
        #expect(Array(refresh.frame(streamID: Self.sid).payload) == header + [3, 0, 0, 0, 1, 0x02, 0, 0, 0, 0, 0, 0, 0, 2, 0xAA])
        let region = SimulatorLaneMessage.frame(seq: 1, keyframe: true, ptsUs: 2, payload: Data([0xAA]),
                                                region: LaneRegion(x: 1, y: 2, w: 3, h: 4))
        #expect(Array(region.frame(streamID: Self.sid).payload)
            == header + [3, 0, 0, 0, 1, 0x09, 0, 0, 0, 0, 0, 0, 0, 2, 0, 1, 0, 2, 0, 3, 0, 4, 0xAA])
    }

    @Test func unknownFrameFlagBitsAreIgnoredAndRegionBoundsChecked() {
        // bit2 (hevc, reserved) and bits 5-7 ignored; payload starts right after pts.
        #expect(decode(frame(body: [3, 0, 0, 0, 1, 0xE4, 0, 0, 0, 0, 0, 0, 0, 2, 7]))
            == .frame(seq: 1, keyframe: false, ptsUs: 2, payload: Data([7])))
        // bit3 set with fewer than 8 bytes left: garbage, nil.
        #expect(decode(frame(body: [3, 0, 0, 0, 1, 0x08, 0, 0, 0, 0, 0, 0, 0, 2, 0, 1, 0])) == nil)
        // bit3 with exactly the region and an empty payload is valid.
        #expect(decode(frame(body: [3, 0, 0, 0, 1, 0x08, 0, 0, 0, 0, 0, 0, 0, 2, 0, 1, 0, 2, 0, 3, 0, 4]))
            == .frame(seq: 1, keyframe: false, ptsUs: 2, payload: Data(), region: LaneRegion(x: 1, y: 2, w: 3, h: 4)))
        // truncated before pts completes: nil.
        #expect(decode(frame(body: [3, 0, 0, 0, 1, 0x01, 0, 0, 0])) == nil)
    }

    @Test func startOptionsRoundTripAndOldStartsStillDecode() {
        roundTrip(.start(version: 1, epoch: 3, maxLongSide: 0, codecPrefs: [.h264]))
        roundTrip(.start(version: 1, epoch: 3, maxLongSide: 0, codecPrefs: [.h264],
                         options: LaneStartOptions(region: LaneRegion(x: 0, y: 0, w: 100, h: 100), outputWidth: 640, outputHeight: 360)))
        roundTrip(.start(version: 1, epoch: 3, maxLongSide: 0, codecPrefs: [.h264],
                         options: LaneStartOptions(region: LaneRegion(x: 5, y: 6, w: 7, h: 8))))
        let header: [UInt8] = [0x40, 0, 0, 7, 0, 0, 0, 0, 0, 0, 0, 0]
        // after codecs: u8 option bits (bit0 region, bit1 output size), region 4 x u16, size 2 x u16
        let start = SimulatorLaneMessage.start(version: 1, epoch: 1, maxLongSide: 0, codecPrefs: [.h264],
                                               options: LaneStartOptions(region: nil, outputWidth: 640, outputHeight: 360))
        #expect(Array(start.frame(streamID: Self.sid).payload) == header + [1, 1, 0, 0, 0, 1, 0, 0, 1, 2, 0x02, 0x02, 0x80, 0x01, 0x68])
        // No option byte = v73 layout, still decodes with options nil.
        #expect(decode(frame(body: [1, 1, 0, 0, 0, 1, 0, 0, 1, 2])) == .start(version: 1, epoch: 1, maxLongSide: 0, codecPrefs: [.h264]))
        // Option bits claiming more than present, unknown option bits with trailing bytes: nil.
        #expect(decode(frame(body: [1, 1, 0, 0, 0, 1, 0, 0, 1, 2, 0x01, 0, 0])) == nil)
        #expect(decode(frame(body: [1, 1, 0, 0, 0, 1, 0, 0, 1, 2, 0x04, 9])) == nil)
        // Option byte 0 = options nil (canonical encode omits it).
        #expect(decode(frame(body: [1, 1, 0, 0, 0, 1, 0, 0, 1, 2, 0x00])) == .start(version: 1, epoch: 1, maxLongSide: 0, codecPrefs: [.h264]))
        // Trailing bytes after a complete option set: nil.
        #expect(decode(frame(body: [1, 1, 0, 0, 0, 1, 0, 0, 1, 2, 0x02, 0x02, 0x80, 0x01, 0x68, 0])) == nil)
        // Size bit with only a width: nil.
        #expect(decode(frame(body: [1, 1, 0, 0, 0, 1, 0, 0, 1, 2, 0x02, 0x02, 0x80])) == nil)
        // All reserved bits with no payload: nil.
        #expect(decode(frame(body: [1, 1, 0, 0, 0, 1, 0, 0, 1, 2, 0xFF])) == nil)
    }

    @Test func emptyStartOptionsEncodeLikeNil() {
        let empty = SimulatorLaneMessage.start(version: 1, epoch: 1, maxLongSide: 0, codecPrefs: [.h264], options: LaneStartOptions())
        let none = SimulatorLaneMessage.start(version: 1, epoch: 1, maxLongSide: 0, codecPrefs: [.h264])
        #expect(empty.frame(streamID: Self.sid).payload == none.frame(streamID: Self.sid).payload)
    }
}
