import Foundation
import Testing
@testable import PercolatorProtocol

/// 178 (#1286): `simulator.rotate` names a direction or an orientation and answers `simulatorRotated`.
@Suite(.timeLimit(.minutes(1))) struct SimulatorRotateWireTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    private func decode<T: Decodable>(_ type: T.Type, _ raw: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(raw.utf8))
    }

    private func encoded(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting.insert(.sortedKeys)
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    @Test func aPre178RotateStillDecodesAsOneTurnRightWithoutATurnNamed() throws {
        let raw = #"{"type":"req","id":1,"method":"simulator.rotate","params":{"sessionID":"h:s","udid":"U"}}"#
        guard case .request(_, .simulatorRotate(let params)) = try decode(Envelope.self, raw) else {
            Issue.record("wrong case"); return
        }
        #expect(params == SimulatorRotateParams(sessionID: Self.session, udid: "U"))
        #expect(params.namesATurn == false)
    }

    @Test func aBareRotateEncodesNoTurnFields() throws {
        #expect(try encoded(SimulatorRotateParams(sessionID: Self.session, udid: "U")) == #"{"sessionID":"h:s","udid":"U"}"#)
    }

    @Test func theParamsGoldenCarriesDirectionAndOrientation() throws {
        let params = SimulatorRotateParams(sessionID: Self.session, udid: "U", direction: .left, orientation: .landscapeRight)
        #expect(try encoded(params) == #"{"direction":"left","orientation":"landscapeRight","sessionID":"h:s","udid":"U"}"#)
        #expect(params.namesATurn)
        #expect(SimulatorRotateParams(sessionID: Self.session, udid: "U", orientation: .portrait).namesATurn)
    }

    @Test func theRotatedAnswerRoundTripsUnderItsKind() throws {
        let raw = #"{"type":"res","id":3,"ok":true,"result":{"kind":"simulatorRotated","value":{"orientation":"landscapeLeft","displayDegrees":270}}}"#
        let envelope = try decode(Envelope.self, raw)
        #expect(envelope == .response(id: 3, .simulatorRotated(SimulatorRotated(orientation: .landscapeLeft, displayDegrees: 270))))
        #expect(try decode(Envelope.self, try encoded(envelope)) == envelope)
    }

    @Test(arguments: [#""direction":"up""#, #""orientation":"sideways""#, #""direction":1"#])
    func anUnknownTurnFailsTheRequest(field: String) {
        let raw = #"{"type":"req","id":1,"method":"simulator.rotate","params":{"sessionID":"h:s","udid":"U","# + field + "}}"
        #expect(throws: (any Error).self) { try decode(Envelope.self, raw) }
    }

    @Test(arguments: [(0, SimulatorOrientation.portrait), (90, .landscapeRight), (180, .portraitUpsideDown), (270, .landscapeLeft),
                      (360, .portrait), (-90, .landscapeLeft), (450, .landscapeRight)])
    func degreesMapToOrientations(degrees: Int, orientation: SimulatorOrientation) {
        #expect(SimulatorOrientation(degrees: degrees) == orientation)
        #expect(SimulatorOrientation(degrees: degrees)?.degrees == ((degrees % 360) + 360) % 360)
    }

    @Test func aPartTurnIsNoOrientation() {
        #expect(SimulatorOrientation(degrees: 45) == nil)
    }
}
