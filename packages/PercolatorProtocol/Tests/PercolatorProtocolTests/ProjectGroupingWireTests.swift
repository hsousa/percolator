import Foundation
import Testing
@testable import PercolatorProtocol

@Suite struct ProjectGroupingWireTests {
    static let host = HostID(rawValue: "h")
    static let projectID = ProjectID(host: host, local: "p")
    private static let grouping = ProjectGrouping(groupByParent: true)

    func roundTrip(_ envelope: Envelope) throws -> Envelope {
        try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope))
    }

    @Test func parentPathDropsTheLastComponent() {
        func parent(_ path: String) -> String { Project(id: Self.projectID, name: "n", path: path, isGitRepository: true).parentPath }
        #expect(parent("/Users/me/Code/app") == "/Users/me/Code")
        #expect(parent("/Users/me/Code/app/") == "/Users/me/Code")
        #expect(parent("/Users/me/Code/app///") == "/Users/me/Code")
        #expect(parent("/x") == "/")
        #expect(parent("/x/") == "/")
        #expect(parent("/") == "/")
        #expect(parent("") == "/")
        #expect(parent("app") == "/")
        #expect(parent("a/b") == "/a")
    }

    @Test func snapshotWithoutProjectGroupingDecodesNil() throws {
        let snapshot = try PercolatorJSON.decoder().decode(Snapshot.self, from: Data(#"{"projects":[],"sessions":[]}"#.utf8))
        #expect(snapshot.projectGrouping == nil)
    }

    @Test func snapshotProjectGroupingRoundTrips() throws {
        let snapshot = Snapshot(projects: [], sessions: [], projectGrouping: Self.grouping)
        let decoded = try PercolatorJSON.decoder().decode(Snapshot.self, from: PercolatorJSON.encoder().encode(snapshot))
        #expect(decoded == snapshot)
        #expect(decoded.projectGrouping == Self.grouping)
    }

    @Test func groupingDefaultsToOffAndRoundTrips() throws {
        #expect(ProjectGrouping.default == ProjectGrouping(groupByParent: false))
        for flag in [true, false] {
            let value = ProjectGrouping(groupByParent: flag)
            let decoded = try PercolatorJSON.decoder().decode(ProjectGrouping.self, from: PercolatorJSON.encoder().encode(value))
            #expect(decoded == value)
        }
    }

    @Test func setGroupingRequestRoundTrips() throws {
        let envelope = Envelope.request(id: 1, .projectsSetGrouping(Self.grouping))
        #expect(try roundTrip(envelope) == envelope)
    }

    @Test func projectGroupingResponseRoundTrips() throws {
        let envelope = Envelope.response(id: 1, .projectGrouping(Self.grouping))
        #expect(try roundTrip(envelope) == envelope)
    }

    @Test func projectsOrderEventRoundTrips() throws {
        let envelope = Envelope.event(SequencedEvent(
            seq: 1, event: .projectsOrder(ProjectOrder(grouping: Self.grouping, ids: [Self.projectID]))
        ))
        #expect(try roundTrip(envelope) == envelope)
    }
}
