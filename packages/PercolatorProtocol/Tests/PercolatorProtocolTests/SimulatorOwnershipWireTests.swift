import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct SimulatorOwnershipWireTests {
    private let session = SessionID(host: HostID(rawValue: "local"), local: "s1")

    private func json(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    private static let base = #""isAvailable":true,"name":"n","runtime":"iOS 27.0","state":"Booted","udid":"U""#

    private func device(owned: Bool?) -> SimulatorDevice {
        SimulatorDevice(udid: "U", name: "n", runtime: "iOS 27.0", state: .booted, isAvailable: true, ownedBySession: owned)
    }

    @Test func anOwnedDeviceCarriesTheFlag() throws {
        let text = "{\(#""isAvailable":true,"name":"n","ownedBySession":true,"runtime":"iOS 27.0","state":"Booted","udid":"U""#)}"
        #expect(try json(device(owned: true)) == text)
        #expect(try decode(SimulatorDevice.self, text) == device(owned: true))
    }

    @Test(arguments: [Bool?.none, false])
    func anUnownedDeviceOmitsTheFlag(_ owned: Bool?) throws {
        #expect(try json(device(owned: owned)) == "{\(Self.base)}")
    }

    @Test(arguments: ["", #","ownedBySession":"yes""#, #","ownedBySession":null"#])
    func anOlderOrMalformedFlagReadsAsNil(_ extra: String) throws {
        #expect(try decode(SimulatorDevice.self, "{\(Self.base)\(extra)}") == device(owned: nil))
    }

    @Test func ensureRequestAndAnswer() throws {
        let request = Request.simulatorEnsure(SimulatorEnsureParams(sessionID: session, type: "iPhone 17"))
        let text = try json(Envelope.request(id: 1, request))
        #expect(text == #"{"id":1,"method":"simulator.ensure","params":{"sessionID":"local:s1","type":"iPhone 17"},"type":"req"}"#)
        #expect(try decode(Envelope.self, text) == .request(id: 1, request))
        let bare = Request.simulatorEnsure(SimulatorEnsureParams(sessionID: session))
        #expect(try json(Envelope.request(id: 2, bare)) == #"{"id":2,"method":"simulator.ensure","params":{"sessionID":"local:s1"},"type":"req"}"#)
        let answer = Envelope.response(id: 1, .simulatorDevice(device(owned: true)))
        #expect(try decode(Envelope.self, try json(answer)) == answer)
        #expect(try json(answer).contains(#""kind":"simulatorDevice""#))
    }
}
