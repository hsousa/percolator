import Foundation
import Testing
@testable import PercolatorProtocol

/// The drain's hold flag (172, #1248): `DaemonShutdownParams.holdNewWork` and `DaemonDrain.holdsNewWork`. Missing on
/// either side means holding (the only drain before 172).
@Suite(.timeLimit(.minutes(1))) struct DaemonDrainHoldWireTests {
    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: Data(json.utf8))
    }

    @Test func shutdownParamsWithHoldGolden() throws {
        let params = DaemonShutdownParams(restart: true, whenIdle: true, holdNewWork: false)
        let golden = #"{"holdNewWork":false,"restart":true,"whenIdle":true}"#
        #expect(try json(params) == golden)
        #expect(try decode(DaemonShutdownParams.self, golden) == params)
        #expect(!params.holdsNewWork)
    }

    @Test func shutdownParamsWithoutHoldOmitItAndHold() throws {
        let params = DaemonShutdownParams(restart: true, whenIdle: true)
        #expect(try json(params) == #"{"restart":true,"whenIdle":true}"#)
        #expect(params.holdsNewWork)
        #expect(try decode(DaemonShutdownParams.self, #"{"whenIdle":true}"#).holdsNewWork)
    }

    @Test func shutdownParamsWithWrongTypedHoldReadMissing() throws {
        let params = try decode(DaemonShutdownParams.self, #"{"holdNewWork":"no","whenIdle":true}"#)
        #expect(params.holdNewWork == nil)
        #expect(params.holdsNewWork)
        #expect(params.waitsForIdle)
    }

    @Test func drainWithHoldGolden() throws {
        let drain = DaemonDrain(action: .restart, blockers: [], holdsNewWork: false)
        let golden = #"{"action":"restart","blockerCount":0,"blockers":[],"holdsNewWork":false}"#
        #expect(try json(drain) == golden)
        #expect(try decode(DaemonDrain.self, golden) == drain)
        #expect(!drain.holds)
    }

    @Test func drainFromAnOlderDaemonHolds() throws {
        let drain = try decode(DaemonDrain.self, #"{"action":"restart","blockerCount":0,"blockers":[]}"#)
        #expect(drain.holdsNewWork == nil)
        #expect(drain.holds)
        #expect(try json(DaemonDrain(action: .quit, blockers: [])) == #"{"action":"quit","blockerCount":0,"blockers":[]}"#)
    }

    @Test func drainWithWrongTypedHoldReadsMissing() throws {
        let drain = try decode(DaemonDrain.self, #"{"action":"quit","blockers":[],"holdsNewWork":1}"#)
        #expect(drain.holdsNewWork == nil)
        #expect(drain.holds)
        #expect(drain.action == .quit)
    }

    @Test func firstNonHoldingProtocolIsThisVersion() {
        #expect(DaemonDrain.firstNonHoldingProtocol == 172)
        #expect(DaemonDrain.firstNonHoldingProtocol <= ProtocolVersion.current)
    }
}
