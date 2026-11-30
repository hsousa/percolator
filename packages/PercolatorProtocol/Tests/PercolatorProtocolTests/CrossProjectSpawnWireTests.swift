import Foundation
import Testing
@testable import PercolatorProtocol

/// 160 (#1132, ADR 0034): a spawn or plan item may name another project on the host; `session.list` names every project.
@Suite(.timeLimit(.minutes(1))) struct CrossProjectSpawnWireTests {
    private static let host = HostID(rawValue: "h")
    private static let session = SessionID(host: host, local: "s")
    private static let project = ProjectID(host: host, local: "p")

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: Data(text.utf8))
    }

    @Test func spawnParamsCarryTheProjectAndOmitItWhenNil() throws {
        let params = SessionSpawnParams(sessionID: Self.session, prompt: "x", projectID: Self.project)
        #expect(try json(params) == #"{"projectID":"h:p","prompt":"x","sessionID":"h:s"}"#)
        #expect(try decode(SessionSpawnParams.self, #"{"projectID":"h:p","prompt":"x","sessionID":"h:s"}"#).projectID == Self.project)
        #expect(try json(SessionSpawnParams(sessionID: Self.session, prompt: "x")) == #"{"prompt":"x","sessionID":"h:s"}"#)
    }

    @Test func aMalformedSpawnProjectFailsTheRequestNeverWidensToTheParents() {
        #expect(throws: (any Error).self) { try decode(SessionSpawnParams.self, #"{"projectID":7,"prompt":"x","sessionID":"h:s"}"#) }
        #expect(throws: (any Error).self) { try decode(SessionSpawnParams.self, #"{"projectID":"nohost","prompt":"x","sessionID":"h:s"}"#) }
    }

    @Test func planItemsCarryTheProjectTolerantly() throws {
        let item = SpawnPlanItem(id: "i", title: "t", purpose: "p", workspace: .root, projectID: Self.project)
        #expect(try json(item) == #"{"id":"i","projectID":"h:p","purpose":"p","title":"t","workspace":"root"}"#)
        #expect(try decode(SpawnPlanItem.self, #"{"id":"i","projectID":"h:p","title":"t"}"#).projectID == Self.project)
        #expect(try decode(SpawnPlanItem.self, #"{"id":"i","projectID":5,"title":"t"}"#).projectID == nil, "malformed reads nil")
        #expect(try decode(SpawnPlanItem.self, #"{"id":"i","title":"t"}"#).projectID == nil, "older item: the parent's project")
    }

    @Test func draftItemsCarryTheProject() throws {
        let draft = SpawnPlanDraftItem(title: "t", purpose: "p", projectID: Self.project)
        #expect(try json(draft) == #"{"projectID":"h:p","purpose":"p","title":"t"}"#)
        #expect(try decode(SpawnPlanDraftItem.self, #"{"projectID":"h:p","purpose":"p","title":"t"}"#) == draft)
    }

    @Test func digestsListProjectsLossilyAndAnOlderAnswerHasNone() throws {
        let digests = SessionDigests(sessions: [], projects: [ProjectDigest(id: Self.project, name: "relay")])
        #expect(try json(digests) == #"{"projects":[{"id":"h:p","name":"relay"}],"sessions":[]}"#)
        #expect(try json(SessionDigests(sessions: [])) == #"{"sessions":[]}"#)
        let lossy = try decode(SessionDigests.self, #"{"projects":[{"id":"h:p","name":"relay"},{"id":3},"x"],"sessions":[]}"#)
        #expect(lossy.projects == [ProjectDigest(id: Self.project, name: "relay")])
        #expect(try decode(SessionDigests.self, #"{"sessions":[]}"#).projects == nil)
        #expect(try decode(SessionDigests.self, #"{"projects":"x","sessions":[]}"#).projects == nil)
    }
}
