import Foundation
import Testing
@testable import PercolatorProtocol

/// #699: `session.spawn` lets an agent create a child session, gated by a person approval or a budget.
@Suite(.timeLimit(.minutes(1))) struct SessionSpawnWireTests {
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    private func makeSession() -> Session {
        Session(
            id: session, projectID: ProjectID(host: HostID(rawValue: "h"), local: "p"), name: "n", workspace: .root, status: .idle,
            agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
    }

    @Test func theSpawnRequestIsPinnedByGoldenJSON() throws {
        let envelope = Envelope.request(id: 4, .sessionSpawn(SessionSpawnParams(sessionID: session, prompt: "fix it", base: "dev")))
        let text = try json(envelope)
        #expect(text == #"{"id":4,"method":"session.spawn","params":{"base":"dev","prompt":"fix it","sessionID":"h:s"},"type":"req"}"#)
        #expect(try decode(Envelope.self, text) == envelope)
    }

    @Test func theSpawnModelAndEffortArePinnedByGoldenJSONAndOptional() throws {
        let params = SessionSpawnParams(sessionID: session, prompt: "x", model: "sonnet", effort: "low")
        let text = try json(Envelope.request(id: 9, .sessionSpawn(params)))
        #expect(text == #"{"id":9,"method":"session.spawn","params":{"effort":"low","model":"sonnet","prompt":"x","sessionID":"h:s"},"type":"req"}"#)
        #expect(try decode(Envelope.self, text) == .request(id: 9, .sessionSpawn(params)))
        let older = try decode(SessionSpawnParams.self, #"{"sessionID":"h:s","prompt":"x"}"#)
        #expect(older.model == nil && older.effort == nil)
    }

    @Test func aSessionDigestCarriesModelAndEffortTolerantly() throws {
        let project = ProjectID(host: HostID(rawValue: "h"), local: "p")
        let digest = SessionDigest(id: session, name: "n", projectID: project, projectName: "P", status: .idle, model: "opus", effort: "high")
        let text = try json(digest)
        #expect(text.contains(#""model":"opus""#) && text.contains(#""effort":"high""#))
        #expect(try decode(SessionDigest.self, text) == digest)
        let bad = text.replacingOccurrences(of: #""model":"opus""#, with: #""model":7"#)
        #expect(try decode(SessionDigest.self, bad).model == nil)
        let plain = try json(SessionDigest(id: session, name: "n", projectID: project, projectName: "P", status: .idle))
        #expect(!plain.contains("model") && !plain.contains("effort"))
    }

    @Test func theCompletionRequestIsPinnedByGoldenJSONAndOlderRequestsDecodeWithoutIt() throws {
        let envelope = Envelope.request(id: 4, .sessionSpawn(SessionSpawnParams(sessionID: session, prompt: "p", completion: "the PR number")))
        let text = try json(envelope)
        #expect(text == #"{"id":4,"method":"session.spawn","params":{"completion":"the PR number","prompt":"p","sessionID":"h:s"},"type":"req"}"#)
        #expect(try decode(Envelope.self, text) == envelope)
        #expect(try decode(SessionSpawnParams.self, #"{"sessionID":"h:s","prompt":"p"}"#).completion == nil)
    }

    @Test(arguments: ["4", #""""#, "null", #"["x"]"#])
    func aMalformedOrBlankCompletionDecodesAsNone(value: String) throws {
        #expect(try decode(SessionSpawnParams.self, #"{"sessionID":"h:s","prompt":"p","completion":\#(value)}"#).completion == nil)
    }

    @Test func aSpawnRequestWithoutAPromptFails() {
        #expect(throws: DecodingError.self) { try decode(SessionSpawnParams.self, #"{"sessionID":"h:s"}"#) }
    }

    @Test func theDetachRequestRoundTripsWithGoldenJSON() throws {
        let envelope = Envelope.request(id: 6, .sessionDetach(SessionTarget(sessionID: session)))
        let text = try json(envelope)
        #expect(text == #"{"id":6,"method":"session.detach","params":{"sessionID":"h:s"},"type":"req"}"#)
        #expect(try decode(Envelope.self, text) == envelope)
    }

    @Test func theStopRequestRoundTripsWithGoldenJSON() throws {
        let envelope = Envelope.request(id: 7, .sessionStop(SessionTarget(sessionID: session)))
        let text = try json(envelope)
        #expect(text == #"{"id":7,"method":"session.stop","params":{"sessionID":"h:s"},"type":"req"}"#)
        #expect(try decode(Envelope.self, text) == envelope)
    }

    @Test func aSessionWithoutParentDecodesAndOmitsTheKey() throws {
        let text = try json(makeSession())
        #expect(!text.contains("parentID"))
        #expect(try decode(Session.self, text).parentID == nil)
    }

    @Test func aMalformedParentReadsNilInsteadOfFailingTheSession() throws {
        var child = makeSession()
        child.parentID = SessionID(host: HostID(rawValue: "h"), local: "p0")
        let text = try json(child).replacingOccurrences(of: #""h:p0""#, with: "7")
        #expect(try decode(Session.self, text).parentID == nil)
    }
}
