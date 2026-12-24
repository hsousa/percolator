import Foundation
import Testing
@testable import PercolatorProtocol

/// `simulator.highCPU` and `BootedSimulator.highCPUSince` (229, #1573).
@Suite(.timeLimit(.minutes(1))) struct SimulatorHighCPUWireTests {
    static let report = SimulatorHighCPU(
        simulator: BootedSimulator(
            udid: "U", name: "n", outside: true, reason: .outside, cpuPercent: 1400, highCPUSince: Date(timeIntervalSince1970: 0)),
        cores: 18)

    @Test func theEventIsPinnedByGoldenJSON() throws {
        let envelope = Envelope.event(SequencedEvent(seq: 3, event: .simulatorHighCPU(Self.report)))
        let json = String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
        #expect(json == #"{"event":"simulator.highCPU","payload":{"cores":18,"simulator":{"cpuPercent":1400,"#
            + #""highCPUSince":"1970-01-01T00:00:00.000Z","name":"n","outside":true,"reason":"outside","udid":"U"}},"seq":3,"type":"evt"}"#)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8)) == envelope)
    }

    @Test(arguments: [#"{"udid":"U"}"#, #"{"udid":"U","highCPUSince":7}"#, #"{"udid":"U","highCPUSince":"soon"}"#])
    func anOlderDaemonsOrMalformedSinceIsNil(json: String) throws {
        #expect(try PercolatorJSON.decoder().decode(BootedSimulator.self, from: Data(json.utf8)).highCPUSince == nil)
    }

    @Test func aReportWithoutItsSimulatorFailsToDecode() {
        let json = #"{"event":"simulator.highCPU","payload":{"cores":8},"seq":3,"type":"evt"}"#
        #expect(throws: DecodingError.self) { try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8)) }
    }
}
