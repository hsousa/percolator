import Foundation
import Testing
@testable import PercolatorProtocol

/// Full Disk Access wire (#243, protocol 44).
@Suite(.timeLimit(.minutes(1))) struct HostAccessWireTests {
    func json(_ envelope: Envelope) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
    }

    func roundTrip(_ envelope: Envelope) throws -> Envelope {
        try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope))
    }

    func snapshot(_ extra: String) throws -> Snapshot {
        try PercolatorJSON.decoder().decode(Snapshot.self, from: Data(#"{"projects":[],"sessions":[]\#(extra)}"#.utf8))
    }

    @Test func aSnapshotWithoutTheFieldDecodesAsUnknown() throws {
        #expect(try snapshot("").fullDiskAccess == nil)
    }

    @Test(arguments: [false, true])
    func aSnapshotCarriesTheFlag(value: Bool) throws {
        #expect(try snapshot(#","fullDiskAccess":\#(value)"#).fullDiskAccess == value)
        let original = Snapshot(projects: [], sessions: [], fullDiskAccess: value)
        let decoded = try PercolatorJSON.decoder().decode(Snapshot.self, from: PercolatorJSON.encoder().encode(original))
        #expect(decoded == original)
    }

    @Test func aNilFlagIsOmittedFromTheSnapshot() throws {
        let data = try PercolatorJSON.encoder().encode(Snapshot(projects: [], sessions: []))
        let keys = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?.keys
        #expect(keys?.contains("fullDiskAccess") == false)
    }

    @Test func aSnapshotWithAWrongTypedFlagIsRefused() {
        #expect(throws: (any Error).self) { try snapshot(#","fullDiskAccess":"yes""#) }
    }

    @Test func theCheckRequestRoundTripsWithoutParams() throws {
        let envelope = Envelope.request(id: 1, .hostCheckAccess)
        #expect(try roundTrip(envelope) == envelope)
        #expect(try json(envelope) == #"{"id":1,"method":"host.checkAccess","type":"req"}"#)
    }

    @Test(arguments: [false, true])
    func theAnswerRoundTrips(value: Bool) throws {
        let envelope = Envelope.response(id: 2, .hostAccess(HostAccess(fullDiskAccess: value)))
        #expect(try roundTrip(envelope) == envelope)
        #expect(try json(envelope) == #"{"id":2,"ok":true,"result":{"kind":"hostAccess","value":{"fullDiskAccess":\#(value)}},"type":"res"}"#)
    }

    @Test(arguments: [false, true])
    func theUpdateEventRoundTrips(value: Bool) throws {
        let envelope = Envelope.event(SequencedEvent(seq: 9, event: .hostAccessUpdated(HostAccess(fullDiskAccess: value))))
        #expect(try roundTrip(envelope) == envelope)
        #expect(try json(envelope) == #"{"event":"host.access","payload":{"fullDiskAccess":\#(value)},"seq":9,"type":"evt"}"#)
    }

    @Test func anUpdateEventWithAnEmptyPayloadIsRefused() {
        #expect(throws: (any Error).self) {
            try PercolatorJSON.decoder().decode(
                Envelope.self, from: Data(#"{"event":"host.access","payload":{},"seq":1,"type":"evt"}"#.utf8)
            )
        }
    }

    @Test func anUpdateEventWithoutAPayloadIsRefused() {
        #expect(throws: (any Error).self) {
            try PercolatorJSON.decoder().decode(
                Envelope.self, from: Data(#"{"event":"host.access","seq":1,"type":"evt"}"#.utf8)
            )
        }
    }

    @Test func anAnswerWithAnEmptyValueIsRefused() {
        #expect(throws: (any Error).self) {
            try PercolatorJSON.decoder().decode(
                Envelope.self, from: Data(#"{"id":3,"ok":true,"result":{"kind":"hostAccess","value":{}},"type":"res"}"#.utf8)
            )
        }
    }
}
