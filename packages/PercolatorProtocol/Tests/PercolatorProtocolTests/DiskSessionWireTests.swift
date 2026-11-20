import Foundation
import Testing
@testable import PercolatorProtocol

/// Session-scoped `disk.usage` / `disk.reclaim` (111, #810, ADR 0018).
@Suite(.timeLimit(.minutes(1))) struct DiskSessionWireTests {
    static let host = HostID(rawValue: "h")
    static let projectID = ProjectID(host: host, local: "p")
    static let sessionID = SessionID(host: host, local: "s")

    func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: Data(json.utf8))
    }

    @Test func theSessionScopedRequestsArePinnedByGoldenJSON() throws {
        let usage = Envelope.request(id: 1, .diskUsage(DiskUsageParams(projectID: Self.projectID, sessionID: Self.sessionID)))
        #expect(try json(usage) == #"{"id":1,"method":"disk.usage","params":{"projectID":"h:p","sessionID":"h:s"},"type":"req"}"#)
        #expect(try decode(Envelope.self, json(usage)) == usage)
        let reclaim = Envelope.request(id: 2, .diskReclaim(DiskReclaimParams(
            projectID: Self.projectID, dryRun: true, items: [DiskReclaimItem(kind: .automatic)], sessionID: Self.sessionID)))
        #expect(try json(reclaim) == #"{"id":2,"method":"disk.reclaim","params":{"dryRun":true,"items":[{"kind":"automatic"}],"#
            + #""projectID":"h:p","sessionID":"h:s"},"type":"req"}"#)
        #expect(try decode(Envelope.self, json(reclaim)) == reclaim)
    }

    /// A malformed session id never reads as "the whole project".
    @Test func aMalformedSessionIDFailsTheRequest() {
        #expect(throws: DecodingError.self) {
            try decode(Envelope.self, #"{"id":1,"method":"disk.usage","params":{"projectID":"h:p","sessionID":7},"type":"req"}"#)
        }
        #expect(throws: DecodingError.self) {
            try decode(Envelope.self, #"{"id":1,"method":"disk.reclaim","params":{"dryRun":true,"projectID":"h:p","sessionID":"nohost"},"type":"req"}"#)
        }
    }

    @Test func theNewAnswerFieldsArePinnedByGoldenJSON() throws {
        let usage = DiskUsage(
            projectID: Self.projectID, scannedAt: Date(timeIntervalSince1970: 0),
            volumes: [DiskVolumeUsage(path: "/", freeBytes: 5, totalBytes: 9, lowSpaceBytes: 3)],
            checkouts: [DiskCheckoutUsage(
                path: "/w", sessionIDs: [Self.sessionID], slot: nil, worktreeBytes: 4, derivedDataBytes: 0, simulatorBytes: 0,
                disposableBytes: 1, disposablePaths: [".build"])]
        )
        #expect(try json(usage) == #"{"checkouts":[{"derivedDataBytes":0,"disposableBytes":1,"disposablePaths":[".build"],"path":"/w","#
            + #""sessionIDs":["h:s"],"simulatorBytes":0,"worktreeBytes":4}],"projectID":"h:p","scannedAt":"1970-01-01T00:00:00.000Z","#
            + #""volumes":[{"freeBytes":5,"lowSpaceBytes":3,"path":"/","totalBytes":9}]}"#)
        #expect(try decode(DiskUsage.self, json(usage)) == usage)
        let entry = DiskReclaimEntry(item: DiskReclaimItem(kind: .automatic), bytes: 2, outcome: .removed, paths: ["a", "b/c"])
        #expect(try json(entry) == #"{"bytes":2,"item":{"kind":"automatic"},"outcome":"removed","paths":["a","b/c"]}"#)
        #expect(try decode(DiskReclaimEntry.self, json(entry)) == entry)
    }

    @Test func malformedNewAnswerFieldsReadAsNil() throws {
        let volume = try decode(DiskVolumeUsage.self, #"{"freeBytes":5,"lowSpaceBytes":"x","path":"\/","totalBytes":9}"#)
        #expect(volume == DiskVolumeUsage(path: "/", freeBytes: 5, totalBytes: 9))
        let checkout = try decode(DiskCheckoutUsage.self, #"{"derivedDataBytes":0,"disposableBytes":0,"disposablePaths":[1],"path":"\/w","#
            + #""sessionIDs":[],"simulatorBytes":0,"worktreeBytes":0}"#)
        #expect(checkout.disposablePaths == nil)
        let entry = try decode(DiskReclaimEntry.self, #"{"bytes":2,"item":{"kind":"automatic"},"outcome":"removed","paths":"a"}"#)
        #expect(entry == DiskReclaimEntry(item: DiskReclaimItem(kind: .automatic), bytes: 2, outcome: .removed))
    }
}
