import Foundation
import Testing
@testable import PercolatorProtocol

/// Pins (#1306, ADR 0044): `simulator.keep`, `slots.simulatorKeep`, `simulatorKept`. Added in 182.
@Suite(.timeLimit(.minutes(1))) struct SimulatorKeepWireTests {
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    private func json(_ envelope: Envelope) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
    }

    private func roundTrip(_ envelope: Envelope) throws -> Envelope {
        try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope))
    }

    @Test func keepRequestGolden() throws {
        let request = Request.simulatorKeep(SimulatorKeepParams(sessionID: session, udid: "U-1", minutes: 45))
        #expect(request.method == "simulator.keep")
        #expect(try json(.request(id: 7, request))
            == #"{"id":7,"method":"simulator.keep","params":{"minutes":45,"sessionID":"h:s","udid":"U-1"},"type":"req"}"#)
        #expect(try roundTrip(.request(id: 7, request)) == .request(id: 7, request))
        // Both optional: omitted, not null.
        let bare = Request.simulatorKeep(SimulatorKeepParams(sessionID: session))
        #expect(try json(.request(id: 8, bare)) == #"{"id":8,"method":"simulator.keep","params":{"sessionID":"h:s"},"type":"req"}"#)
        #expect(try roundTrip(.request(id: 8, bare)) == .request(id: 8, bare))
        #expect(!ProtocolFeature.isSupported(method: "simulator.keep", byPeer: 181))
        #expect(ProtocolFeature.isSupported(method: "simulator.keep", byPeer: 182))
    }

    @Test func slotsKeepRequestGolden() throws {
        let request = Request.slotsSimulatorKeep(SlotSimulatorKeepParams(udid: "U-1", minutes: 30))
        #expect(request.method == "slots.simulatorKeep")
        #expect(try json(.request(id: 7, request)) == #"{"id":7,"method":"slots.simulatorKeep","params":{"minutes":30,"udid":"U-1"},"type":"req"}"#)
        #expect(try roundTrip(.request(id: 7, request)) == .request(id: 7, request))
        #expect(!ProtocolFeature.isSupported(method: "slots.simulatorKeep", byPeer: 181))
        #expect(ProtocolFeature.isSupported(method: "slots.simulatorKeep", byPeer: 182))
    }

    @Test func keptResponseGolden() throws {
        let kept = Response.simulatorKept(SimulatorKept(devices: [SimulatorKept.Device(udid: "U-1", keptUntil: Date(timeIntervalSince1970: 0.25))]))
        #expect(try json(.response(id: 7, kept))
            == #"{"id":7,"ok":true,"result":{"kind":"simulatorKept","value":{"devices":[{"keptUntil":"1970-01-01T00:00:00.250Z","udid":"U-1"}]}},"type":"res"}"#)
        #expect(try roundTrip(.response(id: 7, kept)) == .response(id: 7, kept))
    }

    @Test(arguments: [(nil, 30), (0, 1), (-5, 1), (1, 1), (45, 45), (120, 120), (500, 120)] as [(Int?, Int)])
    func minutesClamp(_ minutes: Int?, _ expected: Int) {
        #expect(SimulatorKeep.clamped(minutes) == expected)
    }
}
