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

    @Test func theAnswerRequestsRoundTripWithGoldenJSON() throws {
        let allow = Envelope.request(id: 1, .spawnApprovalAnswer(SpawnApprovalAnswerParams(requestID: "r", answer: .allow)))
        #expect(try json(allow) == #"{"id":1,"method":"session.spawnApproval.answer","params":{"answer":{"allow":{}},"requestID":"r"},"type":"req"}"#)
        #expect(try decode(Envelope.self, try json(allow)) == allow)
        let deny = Envelope.request(id: 3, .spawnApprovalAnswer(SpawnApprovalAnswerParams(requestID: "r", answer: .deny)))
        #expect(try decode(Envelope.self, try json(deny)) == deny)
    }

    @Test func anUnknownAnswerFailsTheRequest() {
        #expect(throws: DecodingError.self) { try decode(SpawnApprovalAnswerParams.self, #"{"requestID":"r","answer":{"always":{}}}"#) }
    }

    @Test func theRevokeRequestRoundTrips() throws {
        let envelope = Envelope.request(id: 5, .sessionRevokeSpawnBudget(SessionTarget(sessionID: session)))
        let text = try json(envelope)
        #expect(text.contains(#""method":"session.revokeSpawnBudget""#))
        #expect(try decode(Envelope.self, text) == envelope)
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

    @Test func theApprovalEventsRoundTrip() throws {
        let request = SpawnApprovalRequest(
            id: "r", sessionID: session, sessionName: "epic", promptExcerpt: "do x", workspace: "a new worktree off main",
            expiresAt: Date(timeIntervalSince1970: 60)
        )
        let requested = Envelope.event(SequencedEvent(seq: 1, event: .spawnApprovalRequested(request)))
        let text = try json(requested)
        #expect(text.contains(#""event":"session.spawnApproval""#))
        #expect(try decode(Envelope.self, text) == requested)
        #expect(!text.contains("suggested"))
        let resolved = Envelope.event(SequencedEvent(seq: 2, event: .spawnApprovalResolved("r")))
        #expect(try json(resolved).contains(#""event":"session.spawnApproval.resolved""#))
        #expect(try decode(Envelope.self, try json(resolved)) == resolved)
    }

    @Test func theBudgetIsPinnedByGoldenJSONAndValidated() throws {
        let budget = SpawnBudget(max: 5, spent: 1)
        let text = try json(budget)
        #expect(text == #"{"max":5,"spent":1}"#)
        #expect(try decode(SpawnBudget.self, text) == budget)
        #expect(try decode(SpawnBudget.self, #"{"max":5}"#).spent == 0)
        #expect(budget.isValid && !budget.isExhausted)
        #expect(SpawnBudget(max: 2, spent: 2).isExhausted)
        #expect(!SpawnBudget(max: 0).isValid)
        #expect(!SpawnBudget(max: SpawnBudget.ceiling + 1).isValid)
        #expect(SpawnBudget(max: SpawnBudget.ceiling).isValid)
        #expect(SpawnBudget.defaultMax == 5)
    }

    @Test func aBudgetStoredWithMaxConcurrentStillDecodesAndNeverEncodesIt() throws {
        let old = try decode(SpawnBudget.self, #"{"max":5,"maxConcurrent":2,"spent":3}"#)
        #expect(old == SpawnBudget(max: 5, spent: 3))
        #expect(try json(old) == #"{"max":5,"spent":3}"#)
    }

    @Test func theHostSettingsCarryTheSpawnBudgetTolerantly() throws {
        let settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, spawnBudget: 7)
        let text = try json(settings)
        #expect(text.contains(#""spawnBudget":7"#))
        #expect(try decode(HostSettings.self, text).spawnBudget == 7)
        #expect(try decode(HostSettings.self, text.replacingOccurrences(of: #""spawnBudget":7"#, with: #""spawnBudget":"x""#)).spawnBudget == nil)
        #expect(HostSettingKey.spawnBudget == "sessions.spawnBudget")
    }

    @Test func aSessionWithoutParentOrBudgetDecodesAndOmitsTheKeys() throws {
        let plain = makeSession()
        let text = try json(plain)
        #expect(!text.contains("parentID") && !text.contains("spawnBudget"))
        let decoded = try decode(Session.self, text)
        #expect(decoded.parentID == nil && decoded.spawnBudget == nil)
    }

    @Test func aSessionRoundTripsItsParentAndBudget() throws {
        var child = makeSession()
        child.parentID = SessionID(host: HostID(rawValue: "h"), local: "p0")
        child.spawnBudget = SpawnBudget(max: 3, spent: 2)
        let decoded = try decode(Session.self, try json(child))
        #expect(decoded.parentID == child.parentID && decoded.spawnBudget == child.spawnBudget)
    }

    @Test func aMalformedParentOrBudgetReadsNilInsteadOfFailingTheSession() throws {
        var child = makeSession()
        child.parentID = SessionID(host: HostID(rawValue: "h"), local: "p0")
        child.spawnBudget = SpawnBudget(max: 3, spent: 2)
        let text = try json(child).replacingOccurrences(of: #""max":3"#, with: #""max":"many""#).replacingOccurrences(of: #""h:p0""#, with: "7")
        let decoded = try decode(Session.self, text)
        #expect(decoded.parentID == nil && decoded.spawnBudget == nil)
    }
}
