import Foundation
import Testing
@testable import PercolatorProtocol

/// `SimulatorDevice.sessionName` on the wire (210): omitted when nil, tolerant when malformed.
@Suite(.timeLimit(.minutes(1))) struct SimulatorSessionNameWireTests {
    @Test func theNameRoundTripsAndIsOmittedWhenNil() throws {
        var device = SimulatorDevice(udid: "U", name: "n", runtime: "r", state: .booted, isAvailable: true, sessionName: "Fix picker")
        let data = try PercolatorJSON.encoder().encode(device)
        #expect(String(decoding: data, as: UTF8.self).contains(#""sessionName":"Fix picker""#))
        #expect(try PercolatorJSON.decoder().decode(SimulatorDevice.self, from: data) == device)
        device.sessionName = nil
        #expect(!String(decoding: try PercolatorJSON.encoder().encode(device), as: UTF8.self).contains("sessionName"))
    }

    @Test func aMalformedNameReadsAsNil() throws {
        let json = #"{"udid":"U","name":"n","runtime":"r","state":"Booted","isAvailable":true,"sessionName":5}"#
        #expect(try PercolatorJSON.decoder().decode(SimulatorDevice.self, from: Data(json.utf8)).sessionName == nil)
    }
}
