import Foundation
import Testing
@testable import PercolatorProtocol

/// 275 (#1726): `project.clone`, `project.cancelClone`, `project.clones`.
@Suite(.timeLimit(.minutes(1))) struct ProjectCloneWireTests {
    static let host = HostID(rawValue: "mac")

    private func roundTrip(_ envelope: Envelope, _ json: String) throws {
        #expect(String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self) == json)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8)) == envelope)
    }

    @Test func goldens() throws {
        try roundTrip(
            .request(id: 1, .projectClone(ProjectCloneParams(url: "o/r", parent: "~/Code", name: "r", space: SpaceID(host: Self.host, local: "s")))),
            #"{"id":1,"method":"project.clone","params":{"name":"r","parent":"~/Code","space":"mac:s","url":"o/r"},"type":"req"}"#)
        try roundTrip(
            .request(id: 2, .projectCancelClone(ProjectCloneTarget(id: "c"))),
            #"{"id":2,"method":"project.cancelClone","params":{"id":"c"},"type":"req"}"#)
        try roundTrip(
            .response(id: 1, .projectClone(ProjectClone(id: "c", url: "u", path: "/p"))),
            #"{"id":1,"ok":true,"result":{"kind":"projectClone","value":{"id":"c","path":"/p","phase":"connecting","url":"u"}},"type":"res"}"#)
        #expect(ProtocolFeature.all.filter { ["project.clone", "project.cancelClone"].contains($0.method) }.map(\.since) == [275, 275])
    }

    @Test func aBadCloneDropsItselfAndNewerValuesDecode() throws {
        let json = #"{"clones":[{"id":7},{"id":"c","url":"u","path":"/p","phase":"later","percent":250,"space":3,"failure":{"kind":"later"}}]}"#
        let clones = try PercolatorJSON.decoder().decode(ProjectClones.self, from: Data(json.utf8)).clones
        #expect(clones == [ProjectClone(id: "c", url: "u", path: "/p", phase: .unknown, percent: 100, failure: ProjectCloneFailure(kind: .other))])
        #expect(clones.first?.isRunning == true)
    }

    @Test func anOlderSnapshotHasNoClones() throws {
        let snapshot = Snapshot(projects: [], sessions: [])
        let data = try PercolatorJSON.encoder().encode(snapshot)
        #expect(!String(decoding: data, as: UTF8.self).contains("projectClones"))
        #expect(try PercolatorJSON.decoder().decode(Snapshot.self, from: data).projectClones.isEmpty)
    }

    /// Clones block a restart without a session to name; a client before 275 still counts them.
    @Test func clonesCountAsDrainBlockers() {
        let drain = DaemonDrain(action: .restart, blockers: [], clones: 2)
        #expect(drain.blockerCount == 2)
        #expect(!drain.isIdle)
        #expect(DaemonDrain(action: .restart, blockers: [], clones: 0).clones == nil)
    }
}
