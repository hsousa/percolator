import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct SimulatorAttachedWireTests {
    @Test func roundTripsWithAndWithoutRingName() throws {
        for ring in [String?.none, "pcl-ring-1"] {
            let value = SimulatorAttached(
                udid: "A1", streamID: SimulatorWire.streamFlag | 1, width: 1206, height: 2622,
                orientationDegrees: 90, ringName: ring)
            let data = try JSONEncoder().encode(value)
            #expect(try JSONDecoder().decode(SimulatorAttached.self, from: data) == value)
            let text = String(decoding: data, as: UTF8.self)
            #expect(text.contains("ringName") == (ring != nil))
        }
    }

    @Test func absentRingNameDecodesNil() throws {
        let json = #"{"udid":"A","streamID":1073741825,"width":1,"height":2,"orientationDegrees":0}"#
        let value = try JSONDecoder().decode(SimulatorAttached.self, from: Data(json.utf8))
        #expect(value.ringName == nil)
    }

    @Test func responseRoundTripsThroughEnvelope() throws {
        let response = Response.simulatorAttached(SimulatorAttached(
            udid: "A1", streamID: SimulatorWire.streamFlag | 2, width: 10, height: 20,
            orientationDegrees: 0, ringName: nil))
        let envelope = Envelope.response(id: 7, response)
        let data = try JSONEncoder().encode(envelope)
        #expect(try JSONDecoder().decode(Envelope.self, from: data) == envelope)
    }

    @Test func videoStreamFlag() {
        #expect(SimulatorWire.isVideoStream(0x4000_0001))
        #expect(!SimulatorWire.isVideoStream(0x8000_0001))
        #expect(!SimulatorWire.isVideoStream(0x0000_0001))
        #expect(!SimulatorWire.isVideoStream(0xC000_0001))
    }

    @Test func ringLayoutSizes() {
        #expect(SimulatorRingLayout.totalSize(bytesPerRow: 4864, height: 2622) == 64 + 3 * 4864 * 2622)
        #expect(SimulatorRingLayout.slotOffset(1, bytesPerRow: 8, height: 2) == 64 + 16)
    }
}
