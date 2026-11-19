import Foundation
import Testing
@testable import PercolatorProtocol

/// `disk.usage`, `disk.reclaim` and `disk.usageProgress` (109, #804).
@Suite(.timeLimit(.minutes(1))) struct DiskWireTests {
    static let host = HostID(rawValue: "h")
    static let projectID = ProjectID(host: host, local: "p")
    static let usage = DiskUsage(
        projectID: projectID, scannedAt: Date(timeIntervalSince1970: 0.25),
        volumes: [DiskVolumeUsage(path: "/", freeBytes: 5, totalBytes: 9)],
        checkouts: [DiskCheckoutUsage(
            path: "/w/wt-01", sessionIDs: [SessionID(host: host, local: "s")], slot: .held, worktreeBytes: 4, derivedDataBytes: 3,
            simulatorBytes: 2, disposableBytes: 1
        )]
    )
    static let reclaim = DiskReclaimResult(
        projectID: projectID, dryRun: false,
        entries: [
            DiskReclaimEntry(item: DiskReclaimItem(kind: .freeSlot, path: "/w/wt-02"), bytes: 7, outcome: .removed),
            DiskReclaimEntry(item: DiskReclaimItem(kind: .simulatorCaches, udid: "U"), bytes: 0, outcome: .skipped, reason: "booted"),
        ],
        freedBytes: 7
    )

    func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: Data(json.utf8))
    }

    @Test func theRequestsArePinnedByGoldenJSON() throws {
        let usage = Envelope.request(id: 1, .diskUsage(DiskUsageParams(projectID: Self.projectID, refresh: true)))
        #expect(try json(usage) == #"{"id":1,"method":"disk.usage","params":{"projectID":"h:p","refresh":true},"type":"req"}"#)
        #expect(try decode(Envelope.self, json(usage)) == usage)
        let reclaim = Envelope.request(id: 2, .diskReclaim(DiskReclaimParams(
            projectID: Self.projectID, dryRun: false, items: [DiskReclaimItem(kind: .automatic), DiskReclaimItem(kind: .slotBuildOutput, path: "/w")]
        )))
        #expect(try json(reclaim) == #"{"id":2,"method":"disk.reclaim","params":{"dryRun":false,"items":[{"kind":"automatic"},"#
            + #"{"kind":"slotBuildOutput","path":"/w"}],"projectID":"h:p"},"type":"req"}"#)
        #expect(try decode(Envelope.self, json(reclaim)) == reclaim)
    }

    @Test func optionalParamsMayBeOmitted() throws {
        let usage = try decode(Envelope.self, #"{"id":1,"method":"disk.usage","params":{"projectID":"h:p"},"type":"req"}"#)
        #expect(usage == .request(id: 1, .diskUsage(DiskUsageParams(projectID: Self.projectID))))
        let reclaim = try decode(Envelope.self, #"{"id":1,"method":"disk.reclaim","params":{"dryRun":true,"projectID":"h:p"},"type":"req"}"#)
        #expect(reclaim == .request(id: 1, .diskReclaim(DiskReclaimParams(projectID: Self.projectID, dryRun: true))))
    }

    @Test func theAnswersArePinnedByGoldenJSON() throws {
        let usage = Envelope.response(id: 1, .diskUsage(Self.usage))
        #expect(try json(usage) == #"{"id":1,"ok":true,"result":{"kind":"diskUsage","value":{"checkouts":[{"derivedDataBytes":3,"#
            + #""disposableBytes":1,"path":"/w/wt-01","sessionIDs":["h:s"],"simulatorBytes":2,"slot":"held","worktreeBytes":4}],"#
            + #""projectID":"h:p","scannedAt":"1970-01-01T00:00:00.250Z","volumes":[{"freeBytes":5,"path":"/","totalBytes":9}]}},"type":"res"}"#)
        #expect(try decode(Envelope.self, json(usage)) == usage)
        let reclaim = Envelope.response(id: 2, .diskReclaim(Self.reclaim))
        #expect(try json(reclaim) == #"{"id":2,"ok":true,"result":{"kind":"diskReclaim","value":{"dryRun":false,"entries":[{"bytes":7,"#
            + #""item":{"kind":"freeSlot","path":"/w/wt-02"},"outcome":"removed"},{"bytes":0,"item":{"kind":"simulatorCaches","udid":"U"},"#
            + #""outcome":"skipped","reason":"booted"}],"freedBytes":7,"projectID":"h:p"}},"type":"res"}"#)
        #expect(try decode(Envelope.self, json(reclaim)) == reclaim)
    }

    @Test func anUnknownSlotStateReadsAsNoSlot() throws {
        let checkout = try decode(DiskCheckoutUsage.self, #"{"derivedDataBytes":0,"disposableBytes":0,"path":"\/w","sessionIDs":[],"#
            + #""simulatorBytes":0,"slot":"parked","worktreeBytes":0}"#)
        #expect(checkout.slot == nil)
        let missing = try decode(DiskCheckoutUsage.self, #"{"derivedDataBytes":0,"disposableBytes":0,"path":"\/w","sessionIDs":[],"#
            + #""simulatorBytes":0,"worktreeBytes":0}"#)
        #expect(missing.slot == nil)
    }

    @Test func aCheckoutMissingASizeFailsToDecode() {
        #expect(throws: DecodingError.self) {
            try decode(DiskCheckoutUsage.self, #"{"derivedDataBytes":0,"path":"\/w","sessionIDs":[],"simulatorBytes":0,"worktreeBytes":0}"#)
        }
    }

    @Test func aMalformedListEntryIsDroppedAlone() throws {
        let usage = try decode(DiskUsage.self, #"{"checkouts":[{"path":"\/x"},{"derivedDataBytes":0,"disposableBytes":0,"path":"\/w","#
            + #""sessionIDs":[],"simulatorBytes":0,"worktreeBytes":0}],"projectID":"h:p","scannedAt":"1970-01-01T00:00:00Z","#
            + #""volumes":[{"path":"\/"},{"freeBytes":1,"path":"\/v","totalBytes":2}]}"#)
        #expect(usage.checkouts.map(\.path) == ["/w"])
        #expect(usage.volumes == [DiskVolumeUsage(path: "/v", freeBytes: 1, totalBytes: 2)])
        let reclaim = try decode(DiskReclaimResult.self, #"{"dryRun":true,"entries":[{"bytes":1,"item":{"kind":"tart"},"outcome":"candidate"},"#
            + #"{"bytes":2,"item":{"kind":"automatic"},"outcome":"exploded"},{"bytes":3,"item":{"kind":"automatic"},"outcome":"candidate"}],"#
            + #""freedBytes":0,"projectID":"h:p"}"#)
        #expect(reclaim.entries == [DiskReclaimEntry(item: DiskReclaimItem(kind: .automatic), bytes: 3, outcome: .candidate)])
    }

    @Test func anUnknownItemKindFailsTheRequest() {
        #expect(throws: DecodingError.self) {
            try decode(Envelope.self, #"{"id":1,"method":"disk.reclaim","params":{"dryRun":true,"items":[{"kind":"tart"}],"projectID":"h:p"},"type":"req"}"#)
        }
    }

    @Test func theProgressEventIsPinnedByGoldenJSON() throws {
        let envelope = Envelope.event(SequencedEvent(seq: 4, event: .diskUsageProgress(DiskUsageProgress(projectID: Self.projectID, done: 1, total: 3))))
        #expect(try json(envelope) == #"{"event":"disk.usageProgress","payload":{"done":1,"projectID":"h:p","total":3},"seq":4,"type":"evt"}"#)
        #expect(try decode(Envelope.self, json(envelope)) == envelope)
    }
}
