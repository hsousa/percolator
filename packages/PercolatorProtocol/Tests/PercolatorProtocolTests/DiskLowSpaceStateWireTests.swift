import Foundation
import Testing
@testable import PercolatorProtocol

/// `disk.lowSpaceState` + `Snapshot.lowSpaceVolumes` (113, #806): the watched volumes below `disk.lowSpace` right now.
@Suite(.timeLimit(.minutes(1))) struct DiskLowSpaceStateWireTests {
    static let volume = DiskLowVolume(volumePath: "/", freeBytes: 40_000_000_000, thresholdBytes: 50_000_000_000)
    static let state = DiskLowSpaceState(volumes: [volume])

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    @Test func theEventIsPinnedByGoldenJSON() throws {
        let envelope = Envelope.event(SequencedEvent(seq: 3, event: .diskLowSpaceState(Self.state)))
        let json = String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
        #expect(json == #"{"event":"disk.lowSpaceState","payload":{"volumes":[{"freeBytes":40000000000,"#
            + #""thresholdBytes":50000000000,"volumePath":"/"}]},"seq":3,"type":"evt"}"#)
        #expect(try decode(Envelope.self, json) == envelope)
    }

    @Test func aBadVolumeDropsItselfOnly() throws {
        let json = #"{"volumes":[{"freeBytes":1,"thresholdBytes":2,"volumePath":"\/a"},{"freeBytes":"x","thresholdBytes":2,"volumePath":"\/b"},{"freeBytes":1}]}"#
        #expect(try decode(DiskLowSpaceState.self, json).volumes == [DiskLowVolume(volumePath: "/a", freeBytes: 1, thresholdBytes: 2)])
        #expect(try decode(DiskLowSpaceState.self, #"{"volumes":7}"#).volumes.isEmpty, "no list reads as none low")
        #expect(try decode(DiskLowSpaceState.self, #"{}"#).volumes.isEmpty)
    }

    @Test func theSnapshotOmitsAnEmptyListAndDecodesItTolerantly() throws {
        let empty = Snapshot(projects: [], sessions: [])
        #expect(!String(decoding: try PercolatorJSON.encoder().encode(empty), as: UTF8.self).contains("lowSpaceVolumes"))
        let with = Snapshot(projects: [], sessions: [], lowSpaceVolumes: [Self.volume])
        let encoded = String(decoding: try PercolatorJSON.encoder().encode(with), as: UTF8.self)
        #expect(try decode(Snapshot.self, encoded).lowSpaceVolumes == [Self.volume])
        #expect(try decode(Snapshot.self, #"{"projects":[],"sessions":[]}"#).lowSpaceVolumes.isEmpty, "an older daemon sends none")
        let hostile = try decode(Snapshot.self, #"{"projects":[],"sessions":[],"lowSpaceVolumes":"x"}"#)
        #expect(hostile.lowSpaceVolumes.isEmpty, "a bad value never costs the welcome")
        let mixed = try decode(Snapshot.self, #"{"projects":[],"sessions":[],"lowSpaceVolumes":[{"freeBytes":1,"thresholdBytes":2,"volumePath":"\/"},3]}"#)
        #expect(mixed.lowSpaceVolumes == [DiskLowVolume(volumePath: "/", freeBytes: 1, thresholdBytes: 2)])
    }
}
