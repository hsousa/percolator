import Foundation
import Testing
@testable import PercolatorSimWorkerKit

/// The event captured from a real iPhone Duo (Device Hub's hinge slider) as the guest dtuhidd logged it: 152 bytes whose
/// `value` double is the bytes `00 00 00 00 98 a0 52 3e` (0x3E52A09800000000).
private let capturedHex = "d30000000400008107000008736f7572636500001400000968696e67652d736c696465722d636f6e74726f6c0900000870726f76696465720000000028000009636f6d2e6170706c652e5669727475616c697a6174696f6e2e5669727475616c4d616368696e65730500000874797065000000000500000972616e67650000000600000876616c75650000003f0000840000000098a0523e"

private func bytes(hex: String) -> [UInt8] {
    stride(from: 0, to: hex.count, by: 2).map { offset in
        let start = hex.index(hex.startIndex, offsetBy: offset)
        return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
    }
}

@Suite(.timeLimit(.minutes(1))) struct HingeWireTests {
    private static let capturedAngle = Double(bitPattern: 0x3E52_A098_0000_0000)

    @Test func matchesTheCapturedEventByteForByte() {
        #expect(HingeWire.data(angle: Self.capturedAngle) == bytes(hex: capturedHex))
    }

    @Test func theRecordIs152Bytes() {
        #expect(bytes(hex: capturedHex).count == 152)
        for angle in [0.0, 45.5, 90, 180] { #expect(HingeWire.data(angle: angle).count == HingeWire.dataLength) }
        #expect(HingeWire.dataLength == 152)
    }

    @Test func everyAngleOnlyChangesTheTrailingDouble() {
        let base = HingeWire.data(angle: 0)
        for angle in [1.0, 90, 180] {
            let data = HingeWire.data(angle: angle)
            #expect(Array(data.prefix(144)) == Array(base.prefix(144)))
        }
    }

    @Test(arguments: [(0.0, "0000000000000000"), (90.0, "0000000000805640"), (180.0, "0000000000806640")])
    func theAngleIsALittleEndianDoubleInDegrees(angle: Double, hex: String) {
        #expect(Array(HingeWire.data(angle: angle).suffix(8)) == bytes(hex: hex))
    }

    @Test func theMessageIsAVendorDefinedEnvelopeWithRawData() {
        let message = HingeWire.message(angle: 90)
        let data = Data(HingeWire.data(angle: 90))
        #expect(message == .map([
            "featureIdentifier": .text("com.apple.coredevice.feature.remote.hid.vendordefined"),
            "messageType": .text("IndigoVendorDefinedEvent"),
            "isBarrier": .flag(false),
            "payload": .map([
                "usagePage": .unsigned(65377),
                "usage": .unsigned(91),
                "version": .unsigned(0),
                "data": .bytes(data),
            ]),
        ]))
    }

    /// A foldable's rotation is a second vendor event of the same kind (source `orientation-picker-control`, type
    /// `enum`, a string `value` flagged last), the encoding the reference app's guest helper uses.
    @Test func theOrientationEventCarriesTheEnumValueAsALastString() {
        let data = HingeWire.orientationData(.landscapeLeft)
        #expect(Array(data.prefix(8)) == HingeWire.header)
        #expect(data.count % 4 == 0)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("orientation-picker-control") && text.contains("enum") && text.contains("landscape-left"))
        // `value` key then the last string element: length 14, flags 0x09 | 0x80.
        let tail = Array(data.suffix(4 + 16))
        #expect(Array(tail.prefix(4)) == [14, 0, 0, 0x89])
        #expect(Array(tail.dropFirst(4).prefix(14)) == Array("landscape-left".utf8))
        #expect(HingeWire.orientationValue(.portrait) == "portrait")
        #expect(HingeWire.orientationValue(.portraitUpsideDown) == "pud")
        #expect(HingeWire.orientationValue(.landscapeRight) == "landscape-right")
    }
}
