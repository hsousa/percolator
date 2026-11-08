import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct ProjectRemoveWireTests {
    static let projectID = ProjectID(host: HostID(rawValue: "h"), local: "p")

    private func roundTrip(_ envelope: Envelope) throws -> Envelope {
        try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope))
    }

    private func keys(_ value: some Encodable) throws -> [String] {
        (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
    }

    @Test func theRequestRoundTripsWithItsMethod() throws {
        let request = Request.projectRemove(ProjectRemoveParams(projectID: Self.projectID, removeWorktrees: true, force: false))
        #expect(request.method == "project.remove")
        let envelope = Envelope.request(id: 7, request)
        #expect(try roundTrip(envelope) == envelope)
    }

    @Test func theResultRoundTripsWithBothReasons() throws {
        let removal = ProjectRemoval(projectID: Self.projectID, keptWorktrees: [
            KeptWorktree(path: "/w/a", reason: .dirty), KeptWorktree(path: "/w/b", reason: .unmerged),
        ])
        let envelope = Envelope.response(id: 7, .projectRemoved(removal))
        #expect(try roundTrip(envelope) == envelope)
        let json = String(decoding: try PercolatorJSON.encoder().encode(KeptWorktree(path: "/w", reason: .unmerged)), as: UTF8.self)
        #expect(json.contains(#""reason":"unmerged""#))
    }

    @Test func theEventRoundTripsWithItsName() throws {
        let event = Event.projectRemoved(ProjectRemoved(projectID: Self.projectID))
        #expect(event.name == "project.removed")
        let envelope = Envelope.event(SequencedEvent(seq: 3, event: event))
        #expect(try roundTrip(envelope) == envelope)
    }

    @Test func anUnknownReasonFailsToDecode() {
        let data = Data(#"{"path":"/w","reason":"bogus"}"#.utf8)
        #expect(throws: DecodingError.self) { try PercolatorJSON.decoder().decode(KeptWorktree.self, from: data) }
    }

    @Test func theFieldsArePinned() throws {
        #expect(try keys(ProjectRemoveParams(projectID: Self.projectID, removeWorktrees: false, force: false)) == ["force", "projectID", "removeWorktrees"])
        #expect(try keys(ProjectRemoval(projectID: Self.projectID, keptWorktrees: [])) == ["keptWorktrees", "projectID"])
        #expect(try keys(KeptWorktree(path: "/w", reason: .dirty)) == ["path", "reason"])
        #expect(try keys(ProjectRemoved(projectID: Self.projectID)) == ["projectID"])
        #expect([KeptWorktree.Reason.dirty, .unmerged].map(\.rawValue) == ["dirty", "unmerged"])
    }
}
