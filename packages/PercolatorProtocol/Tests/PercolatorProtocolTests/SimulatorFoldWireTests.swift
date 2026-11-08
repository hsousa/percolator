import Foundation
import Testing
@testable import PercolatorProtocol

/// 70 (#293): `simulator.fold` and `SimulatorDeviceState.foldable/hinge`.
@Suite(.timeLimit(.minutes(1))) struct SimulatorFoldWireTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    static let udid = "6F1D2B3A-0000-4000-8000-000000000001"

    private func decode<T: Decodable>(_ type: T.Type, _ raw: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(raw.utf8))
    }

    private func roundTrip<T: Codable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    @Test func theFoldShipsFromVersion70() {
        #expect(ProtocolVersion.current >= 70)
    }

    @Test(arguments: [0.0, 45.5, 90, 180])
    func theFoldRequestRoundTripsAndKeepsItsMethodString(angle: Double) throws {
        let request = Request.simulatorFold(SimulatorFoldParams(sessionID: Self.session, udid: Self.udid, angle: angle))
        #expect(request.method == "simulator.fold")
        #expect(try roundTrip(Envelope.request(id: 7, request)) == .request(id: 7, request))
    }

    @Test func aNonNumericAngleFailsTheRequestDecode() {
        let raw = #"{"type":"req","id":1,"method":"simulator.fold","params":{"sessionID":"h:s","udid":"U","angle":"90"}}"#
        #expect(throws: (any Error).self) { try decode(Envelope.self, raw) }
        let missing = #"{"type":"req","id":1,"method":"simulator.fold","params":{"sessionID":"h:s","udid":"U"}}"#
        #expect(throws: (any Error).self) { try decode(Envelope.self, missing) }
    }

    @Test func unknownParamFieldsAreTolerated() throws {
        let raw = #"{"type":"req","id":1,"method":"simulator.fold","params":{"sessionID":"h:s","udid":"U","angle":90,"future":1}}"#
        guard case .request(_, .simulatorFold(let params)) = try decode(Envelope.self, raw) else {
            Issue.record("wrong case"); return
        }
        #expect(params.angle == 90)
    }

    @Test func aStateFromAnOlderDaemonDecodesAsNotFoldable() throws {
        let state = try decode(SimulatorDeviceState.self, #"{"udid":"U","status":"running","capabilities":["hid"]}"#)
        #expect(state.foldable == nil)
        #expect(state.hinge == nil)
    }

    @Test func foldableAndHingeRoundTripAndAMalformedHingeIsDropped() throws {
        let state = SimulatorDeviceState(udid: "U", status: .running, capabilities: ["fold"], foldable: true, hinge: 90)
        #expect(try roundTrip(state) == state)
        let bad = try decode(SimulatorDeviceState.self, #"{"udid":"U","status":"running","foldable":"yes","hinge":"wide"}"#)
        #expect(bad.foldable == nil && bad.hinge == nil)
    }

    @Test func nullFoldableAndHingeDecodeAsAbsent() throws {
        let state = try decode(SimulatorDeviceState.self, #"{"udid":"U","status":"running","foldable":null,"hinge":null}"#)
        #expect(state.foldable == nil && state.hinge == nil)
    }

    @Test func aNumericFoldableIsDroppedAndAnIntegerHingeIsKept() throws {
        let state = try decode(SimulatorDeviceState.self, #"{"udid":"U","status":"running","foldable":1,"hinge":90}"#)
        #expect(state.foldable == nil && state.hinge == 90)
        let off = try decode(SimulatorDeviceState.self, #"{"udid":"U","status":"running","foldable":false,"hinge":12.5}"#)
        #expect(off.foldable == false && off.hinge == 12.5)
    }

    @Test func aSingleScreenStateEncodesNoNewKeys() throws {
        let data = try PercolatorJSON.encoder().encode(SimulatorDeviceState(udid: "U", status: .running))
        let json = String(decoding: data, as: UTF8.self)
        #expect(!json.contains("foldable") && !json.contains("hinge"))
    }
}
