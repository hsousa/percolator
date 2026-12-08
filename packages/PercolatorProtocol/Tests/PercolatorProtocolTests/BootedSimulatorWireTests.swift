import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1)))
struct BootedSimulatorWireTests {
    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    private let date = Date(timeIntervalSince1970: 0.25)

    @Test func goldenEntry() throws {
        let entry = BootedSimulator(
            udid: "U1", name: "ptr-app-iphone", deviceType: "iPhone 17 Pro", runtime: "iOS 27.0",
            sessionID: SessionID(host: HostID(rawValue: "h"), local: "s"), checkout: "wt-02", outside: false, reason: .test,
            bootedAt: date, lastUsedAt: date, footprintBytes: 2_000, processes: 212, cpuPercent: 3.5)
        let golden = #"{"bootedAt":"1970-01-01T00:00:00.250Z","checkout":"wt-02","cpuPercent":3.5,"deviceType":"iPhone 17 Pro","#
            + #""footprintBytes":2000,"lastUsedAt":"1970-01-01T00:00:00.250Z","name":"ptr-app-iphone","outside":false,"#
            + #""processes":212,"reason":"test","runtime":"iOS 27.0","sessionID":"h:s","udid":"U1"}"#
        #expect(try json(entry) == golden)
        #expect(try decode(BootedSimulator.self, golden) == entry)
        #expect(entry.id == "U1")
    }

    @Test func unknownReasonAndWrongTypesAreTolerated() throws {
        let entry = try decode(
            BootedSimulator.self, #"{"udid":"U1","name":"a","outside":false,"reason":"parked","processes":"many","bootedAt":7}"#)
        #expect(entry.reason == .unknown)
        #expect(entry.processes == nil)
        #expect(entry.bootedAt == nil)
        // Missing flags never read as owned.
        let bare = try decode(BootedSimulator.self, #"{"udid":"U2"}"#)
        #expect(bare.outside)
        #expect(bare.reason == .unknown)
        #expect(bare.name == "")
    }

    @Test func snapshotDropsAMalformedEntry() throws {
        let snapshot = try decode(
            SlotSnapshot.self,
            #"{"revision":1,"pools":[],"jobs":[],"simulators":[{"name":"no udid"},{"udid":"U1","name":"a","outside":true,"reason":"outside"},3]}"#)
        #expect(snapshot.simulators == [BootedSimulator(udid: "U1", name: "a", outside: true, reason: .outside)])
    }

    @Test func anOlderOrMalformedSnapshotHasNoSimulators() throws {
        #expect(try decode(SlotSnapshot.self, #"{"revision":1,"pools":[],"jobs":[]}"#).simulators == nil)
        #expect(try decode(SlotSnapshot.self, #"{"revision":1,"pools":[],"jobs":[],"simulators":"x"}"#).simulators == nil)
        #expect(try json(SlotSnapshot.empty) == #"{"jobs":[],"pools":[],"revision":0}"#)
    }

    @Test func samplesRequestAndAnswer() throws {
        let request = Envelope.request(id: 4, .slotsSimulatorSamples(SlotSimulatorParams(udid: "U1")))
        #expect(try json(request) == #"{"id":4,"method":"slots.simulatorSamples","params":{"udid":"U1"},"type":"req"}"#)
        #expect(try decode(Envelope.self, try json(request)) == request)
        let answer = Envelope.response(id: 4, .slotSimulatorSamples([
            SlotTimelineSample(at: date, cpuPercent: 1, footprintBytes: 2, processes: 3),
        ]))
        #expect(try decode(Envelope.self, try json(answer)) == answer)
    }

    @Test func anOlderDaemonIsNeverAskedForSamples() {
        let request = Request.slotsSimulatorSamples(SlotSimulatorParams(udid: "U1"))
        #expect(ProtocolFeature.refusal(for: request, peerVersion: 179) != nil)
        #expect(ProtocolFeature.refusal(for: request, peerVersion: 180) == nil)
    }
}
