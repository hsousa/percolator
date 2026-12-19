import Foundation
import Testing
@testable import PercolatorProtocol

/// `SimulatorState.listProblem` on the wire (214, #1477).
@Suite(.timeLimit(.minutes(1))) struct SimulatorListProblemWireTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    private func decode(_ raw: String) throws -> SimulatorState {
        try PercolatorJSON.decoder().decode(SimulatorState.self, from: Data(raw.utf8))
    }

    @Test func aListProblemRoundTripsAsGoldenJSON() throws {
        let state = SimulatorState(sessionID: Self.session, devices: [], attached: [], listProblem: "simctl failed")
        let json = String(decoding: try PercolatorJSON.encoder().encode(state), as: UTF8.self)
        #expect(json == #"{"attached":[],"devices":[],"listProblem":"simctl failed","sessionID":"h:s"}"#)
        #expect(try decode(json) == state)
    }

    @Test func aStateWithoutTheKeyDecodesNil() throws {
        #expect(try decode(#"{"attached":[],"devices":[],"sessionID":"h:s"}"#).listProblem == nil)
    }

    @Test func aNonStringListProblemDecodesNilWithoutFailing() throws {
        let state = try decode(#"{"attached":[],"devices":[],"listProblem":5,"sessionID":"h:s"}"#)
        #expect(state.listProblem == nil)
        #expect(state.sessionID == Self.session)
    }

    @Test func nilIsOmittedWhenEncoding() throws {
        let json = String(decoding: try PercolatorJSON.encoder().encode(SimulatorState(sessionID: Self.session, devices: [], attached: [])), as: UTF8.self)
        #expect(!json.contains("listProblem"))
    }
}
