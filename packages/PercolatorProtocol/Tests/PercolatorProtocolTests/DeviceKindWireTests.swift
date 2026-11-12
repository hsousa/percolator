import Foundation
import Testing
@testable import PercolatorProtocol

/// `Device.kind` (91, #433): the client kind a paired device last connected as. Optional and tolerant: an older daemon's
/// device (no key) and a value this build doesn't know both read nil.
@Suite(.timeLimit(.minutes(1)))
struct DeviceKindWireTests {
    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode(_ text: String) throws -> Device {
        try PercolatorJSON.decoder().decode(Device.self, from: Data(text.utf8))
    }

    @Test func encodesKindWhenSet() throws {
        let device = Device(id: "d-1", name: "Phone", publicKey: "k", addedAt: Date(timeIntervalSince1970: 0), kind: .ios)
        #expect(try json(device) == #"{"addedAt":"1970-01-01T00:00:00.000Z","id":"d-1","kind":"ios","name":"Phone","publicKey":"k"}"#)
    }

    @Test func omitsKindWhenNil() throws {
        let device = Device(id: "d-1", name: "Phone", publicKey: "k", addedAt: Date(timeIntervalSince1970: 0))
        #expect(try json(device) == #"{"addedAt":"1970-01-01T00:00:00.000Z","id":"d-1","name":"Phone","publicKey":"k"}"#)
    }

    @Test func olderDeviceDecodesWithoutKind() throws {
        let device = try decode(#"{"addedAt":"1970-01-01T00:00:00.000Z","id":"d-1","name":"Phone","publicKey":"k"}"#)
        #expect(device.kind == nil)
        #expect(device.name == "Phone")
    }

    @Test(arguments: [#""watch""#, "3", "null", "{}"])
    func unknownOrMalformedKindDecodesNil(_ raw: String) throws {
        let device = try decode(#"{"addedAt":"1970-01-01T00:00:00.000Z","id":"d-1","kind":"# + raw + #","name":"P","publicKey":"k"}"#)
        #expect(device.kind == nil)
        #expect(device.id == "d-1")
    }

    @Test func roundTripsEveryKind() throws {
        for kind in ClientKind.allCases {
            let device = Device(id: "d-1", name: "P", publicKey: "k", addedAt: Date(timeIntervalSince1970: 0), kind: kind)
            #expect(try decode(json(device)).kind == kind)
        }
    }
}
