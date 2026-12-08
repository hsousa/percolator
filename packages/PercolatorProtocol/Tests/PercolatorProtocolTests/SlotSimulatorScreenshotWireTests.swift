import Foundation
import Testing
@testable import PercolatorProtocol

/// The build queue's simulator still (#1308, ADR 0044): `slots.simulatorScreenshot` and the detail's `BootedSimulator`
/// fields. Added in 183.
@Suite(.timeLimit(.minutes(1))) struct SlotSimulatorScreenshotWireTests {
    private func json(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting.insert(.sortedKeys)
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    @Test func requestGolden() throws {
        let envelope = Envelope.request(id: 7, .slotsSimulatorScreenshot(SlotSimulatorParams(udid: "U-1")))
        let golden = #"{"id":7,"method":"slots.simulatorScreenshot","params":{"udid":"U-1"},"type":"req"}"#
        #expect(try json(envelope) == golden)
        #expect(try decode(Envelope.self, golden) == envelope)
        #expect(!ProtocolFeature.isSupported(method: "slots.simulatorScreenshot", byPeer: 182))
        #expect(ProtocolFeature.isSupported(method: "slots.simulatorScreenshot", byPeer: 183))
    }

    @Test func responseGolden() throws {
        let envelope = Envelope.response(
            id: 7, .slotSimulatorScreenshot(SlotSimulatorScreenshot(jpeg: Data([1, 2, 3]), foregroundBundleID: "com.example.game")))
        let golden = #"{"id":7,"ok":true,"result":{"kind":"slotSimulatorScreenshot","value":{"foregroundBundleID":"com.example.game","jpeg":"AQID"}},"type":"res"}"#
        #expect(try json(envelope) == golden)
        #expect(try decode(Envelope.self, golden) == envelope)
    }

    @Test func aMissingOrMalformedForegroundAppReadsNil() throws {
        for text in [#"{"jpeg":"AQID"}"#, #"{"jpeg":"AQID","foregroundBundleID":7}"#] {
            #expect(try decode(SlotSimulatorScreenshot.self, text) == SlotSimulatorScreenshot(jpeg: Data([1, 2, 3])))
        }
    }

    @Test func keptAtAndOverCapRoundTripAndAreTolerant() throws {
        let device = BootedSimulator(
            udid: "U", name: "n", outside: false, reason: .kept, keptAt: Date(timeIntervalSince1970: 5), nextShutdownOverCap: true)
        #expect(try decode(BootedSimulator.self, try json(device)) == device)
        let hostile = try decode(BootedSimulator.self, #"{"udid":"U","keptAt":true,"nextShutdownOverCap":"yes"}"#)
        #expect(hostile.keptAt == nil)
        #expect(hostile.nextShutdownOverCap == nil)
    }
}
