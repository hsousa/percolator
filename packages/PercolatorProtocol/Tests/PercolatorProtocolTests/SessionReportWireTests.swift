import Foundation
import Testing
@testable import PercolatorProtocol

/// #698: `session.report` lets a session's agent say it is done, blocked or failed; the claim rides `Session.outcome`.
@Suite(.timeLimit(.minutes(1))) struct SessionReportWireTests {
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
            agents: [Agent(id: AgentID(host: HostID(rawValue: "h"), local: "a"), conversationID: nil, previousConversationIDs: [])],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
    }

    @Test func theRequestIsPinnedByGoldenJSON() throws {
        let envelope = Envelope.request(id: 4, .sessionReport(SessionReportParams(sessionID: session, state: .blocked, summary: "needs the API key")))
        let text = try json(envelope)
        #expect(text == #"{"id":4,"method":"session.report","params":{"sessionID":"h:s","state":"blocked","summary":"needs the API key"},"type":"req"}"#)
        #expect(try decode(Envelope.self, text) == envelope)
    }

    @Test func aRequestWithAnUnknownStateFails() {
        #expect(throws: DecodingError.self) {
            try decode(SessionReportParams.self, #"{"sessionID":"h:s","state":"meh","summary":"x"}"#)
        }
    }

    @Test func aRequestWithoutASummaryFails() {
        #expect(throws: DecodingError.self) { try decode(SessionReportParams.self, #"{"sessionID":"h:s","state":"done"}"#) }
    }

    @Test func theOutcomeIsPinnedByGoldenJSON() throws {
        let outcome = SessionOutcome(state: .done, summary: "all green", at: Date(timeIntervalSince1970: 0.25))
        let text = try json(outcome)
        #expect(text == #"{"at":"1970-01-01T00:00:00.250Z","state":"done","summary":"all green"}"#)
        #expect(try decode(SessionOutcome.self, text) == outcome)
    }

    @Test func everyStateHasAStableRawValue() {
        #expect(SessionOutcomeState.allCases.map(\.rawValue) == ["done", "blocked", "failed", "handoff"])
    }

    @Test func aSessionWithoutAnOutcomeDecodesAndOmitsTheKey() throws {
        let plain = makeSession()
        #expect(plain.outcome == nil)
        #expect(!(try json(plain)).contains("outcome"))
        let decoded = try decode(Session.self, try json(plain))
        #expect(decoded.outcome == nil)
    }

    @Test func aSessionRoundTripsItsOutcome() throws {
        var reported = makeSession()
        reported.agents[0].outcome = SessionOutcome(state: .failed, summary: "tests red", at: Date(timeIntervalSince1970: 1))
        #expect(try decode(Session.self, try json(reported)).outcome == reported.outcome)
    }

    @Test func aMalformedOutcomeReadsNilInsteadOfFailingTheSession() throws {
        var reported = makeSession()
        reported.agents[0].outcome = SessionOutcome(state: .done, summary: "x", at: Date(timeIntervalSince1970: 1))
        let text = try json(reported).replacingOccurrences(of: #""state":"done""#, with: #""state":"someday""#)
        #expect(try decode(Session.self, text).outcome == nil)
    }

    @Test func theReportNotificationKindsRoundTrip() throws {
        for kind in [NotificationKind.reportedDone, .reportedBlocked, .reportedFailed, .reportedHandoff] {
            #expect(try decode(NotificationKind.self, try json(kind)) == kind)
        }
        #expect(NotificationKind.reportedDone.rawValue == "reportedDone")
    }

    // MARK: - Hand-off and the confirmed done (159, #1120)

    @Test func aConfirmedRequestIsPinnedByGoldenJSON() throws {
        let envelope = Envelope.request(id: 5, .sessionReport(SessionReportParams(sessionID: session, state: .done, summary: "shipped", confirm: true)))
        let text = try json(envelope)
        #expect(text == #"{"id":5,"method":"session.report","params":{"confirm":true,"sessionID":"h:s","state":"done","summary":"shipped"},"type":"req"}"#)
        #expect(try decode(Envelope.self, text) == envelope)
    }

    @Test func confirmIsOmittedUnlessTrue() throws {
        #expect(!(try json(SessionReportParams(sessionID: session, state: .done, summary: "x"))).contains("confirm"))
        #expect(!(try json(SessionReportParams(sessionID: session, state: .done, summary: "x", confirm: false))).contains("confirm"))
    }

    @Test func aMalformedConfirmReadsUnconfirmed() throws {
        let params = try decode(SessionReportParams.self, #"{"sessionID":"h:s","state":"done","summary":"x","confirm":"yes"}"#)
        #expect(params.confirm == nil)
    }

    @Test func aHandoffOutcomeRoundTrips() throws {
        let outcome = SessionOutcome(state: .handoff, summary: "run /ptr:done", at: Date(timeIntervalSince1970: 0.25))
        let text = try json(outcome)
        #expect(text == #"{"at":"1970-01-01T00:00:00.250Z","state":"handoff","summary":"run /ptr:done"}"#)
        #expect(try decode(SessionOutcome.self, text) == outcome)
    }

    /// 189 (#1366): an inferred outcome says so; a reported one omits the key; a malformed flag reads as reported.
    @Test func anInferredOutcomeRoundTripsAndAReportedOneOmitsTheFlag() throws {
        let inferred = SessionOutcome(state: .done, summary: "landed", at: Date(timeIntervalSince1970: 0.25), inferred: true)
        let text = try json(inferred)
        #expect(text == #"{"at":"1970-01-01T00:00:00.250Z","inferred":true,"state":"done","summary":"landed"}"#)
        #expect(try decode(SessionOutcome.self, text) == inferred)
        #expect(try !json(SessionOutcome(state: .done, summary: "x", at: Date(timeIntervalSince1970: 0), inferred: false)).contains("inferred"))
        let malformed = try decode(SessionOutcome.self, #"{"at":"1970-01-01T00:00:00.250Z","inferred":"yes","state":"done","summary":"x"}"#)
        #expect(!malformed.isInferred && malformed.summary == "x")
    }

    @Test func reportUnconfirmedHasAStableCode() throws {
        #expect(ProtocolError.Code.reportUnconfirmed.rawValue == "reportUnconfirmed")
        #expect(try decode(ProtocolError.Code.self, #""reportUnconfirmed""#) == .reportUnconfirmed)
    }
}
