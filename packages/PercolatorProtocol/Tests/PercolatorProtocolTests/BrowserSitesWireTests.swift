import Foundation
import Testing
@testable import PercolatorProtocol

/// 77 (#321): per-project browser site approval requests, events, answer and error codes.
@Suite(.timeLimit(.minutes(1))) struct BrowserSitesWireTests {
    static let host = HostID(rawValue: "h")
    static let session = SessionID(host: host, local: "s")
    static let tab = BrowserTabID(host: host, local: "b")

    private func roundTrip<T: Codable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    private func decodeRequest(_ method: String, _ params: String) throws -> Request {
        let envelope = try PercolatorJSON.decoder().decode(Envelope.self, from: Data(#"{"id":1,"method":"\#(method)","params":\#(params),"type":"req"}"#.utf8))
        guard case .request(_, let request) = envelope else { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "\(envelope)")) }
        return request
    }

    private func approval(_ json: String) throws -> BrowserApprovalRequest {
        try PercolatorJSON.decoder().decode(BrowserApprovalRequest.self, from: Data(json.utf8))
    }

    @Test func theSurfaceShipsFromVersion77() {
        #expect(ProtocolVersion.current >= 77)
    }

    @Test func everyRequestRoundTripsAndKeepsItsMethodString() throws {
        let cases: [(Request, String)] = [
            (.browserSitesList(BrowserSitesProject(project: "/p")), "browserSites.list"),
            (.browserSitesRevoke(BrowserSitesRevokeParams(project: "/p", site: "example.com")), "browserSites.revoke"),
            (.browserSitesAnswer(BrowserSitesAnswerParams(requestID: "r", answer: .allowOnce)), "browserSites.answer"),
            (.browserSitesClear(BrowserSitesClearParams(project: "/p", site: "example.com")), "browserSites.clear"),
        ]
        for (request, method) in cases {
            #expect(request.method == method)
            #expect(try roundTrip(Envelope.request(id: 3, request)) == .request(id: 3, request))
        }
        #expect(try decodeRequest("browserSites.answer", #"{"requestID":"r","answer":"allowOnce"}"#)
            == .browserSitesAnswer(BrowserSitesAnswerParams(requestID: "r", answer: .allowOnce)))
    }

    @Test func theGrantsAnswerRoundTrips() throws {
        let two = [BrowserSiteGrant(site: "example.com", decision: .allow), BrowserSiteGrant(site: "evil.test", decision: .deny)]
        for list in [BrowserSiteGrantList(grants: []), BrowserSiteGrantList(grants: two, persisted: true), BrowserSiteGrantList(grants: two, persisted: false)] {
            let response = Response.browserSiteGrants(list)
            #expect(try roundTrip(Envelope.response(id: 3, response)) == .response(id: 3, response))
        }
        let raw = String(decoding: try PercolatorJSON.encoder().encode(Envelope.response(id: 3, .browserSiteGrants(BrowserSiteGrantList(grants: [])))), as: UTF8.self)
        #expect(raw.contains(#""kind":"browserSiteGrants""#), "\(raw)")
    }

    @Test func theGrantListToleratesAMissingOrMalformedPersistedFlag() throws {
        let missing = try PercolatorJSON.decoder().decode(BrowserSiteGrantList.self, from: Data(#"{"grants":[]}"#.utf8))
        #expect(missing == BrowserSiteGrantList(grants: []))
        let bad = try PercolatorJSON.decoder().decode(BrowserSiteGrantList.self, from: Data(#"{"grants":[],"persisted":"no"}"#.utf8))
        #expect(bad.persisted == nil)
    }

    @Test func bothEventsRoundTripWithTheirNames() throws {
        let requested = Event.browserApprovalRequested(BrowserApprovalRequest(
            id: "r", sessionID: Self.session, tabID: Self.tab, project: "/p", site: "example.com", url: "https://example.com/a", firstGrant: true))
        let resolved = Event.browserApprovalResolved("r")
        #expect(requested.name == "browser.approval")
        #expect(resolved.name == "browser.approval.resolved")
        for event in [requested, resolved] {
            let envelope = Envelope.event(SequencedEvent(seq: 5, event: event))
            #expect(try roundTrip(envelope) == envelope)
        }
    }

    @Test func anApprovalWithoutItsOptionalFieldsDecodes() throws {
        let decoded = try approval(#"{"id":"r","sessionID":"h:s","project":"/p","site":"example.com"}"#)
        #expect(decoded.tabID == nil)
        #expect(decoded.url == nil)
        #expect(decoded.firstGrant == false)
        #expect(decoded == BrowserApprovalRequest(id: "r", sessionID: Self.session, project: "/p", site: "example.com"))
    }

    @Test func nilOptionalsAreOmittedWhenEncoding() throws {
        let raw = String(decoding: try PercolatorJSON.encoder().encode(BrowserApprovalRequest(id: "r", sessionID: Self.session, project: "/p", site: "s")), as: UTF8.self)
        #expect(!raw.contains("tabID") && !raw.contains("url"), "\(raw)")
    }

    @Test func malformedOptionalsAndAnOverlongURLDegradeToDefaults() throws {
        let long = String(repeating: "a", count: BrowserApprovalRequest.maxURLBytes + 1)
        let decoded = try approval(#"{"id":"r","sessionID":"h:s","project":"/p","site":"s","tabID":5,"url":"\#(long)","firstGrant":"yes"}"#)
        #expect(decoded.tabID == nil && decoded.url == nil && decoded.firstGrant == false)
        let fits = String(repeating: "a", count: BrowserApprovalRequest.maxURLBytes)
        #expect(try approval(#"{"id":"r","sessionID":"h:s","project":"/p","site":"s","url":"\#(fits)"}"#).url == fits)
    }

    /// 94 (#547): who asks. Nil (omitted) is the session's agent; an older daemon's payload has none.
    @Test func theAskerRoundTripsAndIsOmittedForTheAgent() throws {
        let asked = BrowserApprovalRequest(id: "r", sessionID: Self.session, project: "/p", site: "s", asker: "from \"x\" on ttys003, outside Percolator")
        #expect(try roundTrip(asked) == asked)
        let raw = String(decoding: try PercolatorJSON.encoder().encode(asked), as: UTF8.self)
        #expect(raw.contains(#""asker":"from \"x\" on ttys003, outside Percolator""#), "\(raw)")
        let agent = String(decoding: try PercolatorJSON.encoder().encode(BrowserApprovalRequest(id: "r", sessionID: Self.session, project: "/p", site: "s")), as: UTF8.self)
        #expect(!agent.contains("asker"), "\(agent)")
        #expect(try approval(#"{"id":"r","sessionID":"h:s","project":"/p","site":"s"}"#).asker == nil)
    }

    @Test func aMalformedAskerIsNilAndAnOverlongOneIsCutAtACharacter() throws {
        #expect(try approval(#"{"id":"r","sessionID":"h:s","project":"/p","site":"s","asker":5}"#).asker == nil)
        let long = String(repeating: "é", count: BrowserApprovalRequest.maxAskerBytes)
        let decoded = try approval(#"{"id":"r","sessionID":"h:s","project":"/p","site":"s","asker":"\#(long)"}"#)
        #expect(decoded.asker == String(repeating: "é", count: BrowserApprovalRequest.maxAskerBytes / 2))
    }

    @Test func anApprovalMissingARequiredFieldFails() {
        #expect(throws: (any Error).self) { try approval(#"{"id":"r","sessionID":"h:s","project":"/p"}"#) }
    }

    @Test func anUnknownAnswerIsRejected() {
        #expect(throws: (any Error).self) { try decodeRequest("browserSites.answer", #"{"requestID":"r","answer":"always"}"#) }
        #expect(throws: (any Error).self) { try PercolatorJSON.decoder().decode(BrowserApprovalAnswer.self, from: Data(#""Allow""#.utf8)) }
        #expect(throws: (any Error).self) { try decodeRequest("browserSites.answer", #"{"requestID":"r"}"#) }
    }

    @Test func answerRawValuesArePinned() {
        #expect(BrowserApprovalAnswer.allow.rawValue == "allow")
        #expect(BrowserApprovalAnswer.allowOnce.rawValue == "allowOnce")
        #expect(BrowserApprovalAnswer.deny.rawValue == "deny")
        #expect(BrowserSiteDecision.allow.rawValue == "allow" && BrowserSiteDecision.deny.rawValue == "deny")
    }

    @Test func aGrantWithAnUnknownDecisionFails() {
        #expect(throws: (any Error).self) {
            try PercolatorJSON.decoder().decode(BrowserSiteGrant.self, from: Data(#"{"site":"a.com","decision":"maybe"}"#.utf8))
        }
    }

    @Test func theNewErrorCodesRoundTripAndUnknownStaysInternalError() throws {
        for code in [ProtocolError.Code.siteDenied, .approvalRequired] {
            #expect(try roundTrip(ProtocolError(code: code, message: "m")) == ProtocolError(code: code, message: "m"))
        }
        #expect(ProtocolError.Code.siteDenied.rawValue == "siteDenied")
        #expect(ProtocolError.Code.approvalRequired.rawValue == "approvalRequired")
        let unknown = try PercolatorJSON.decoder().decode(ProtocolError.self, from: Data(#"{"code":"fromTheFuture","message":"m"}"#.utf8))
        #expect(unknown.code == .internalError)
    }

    @Test func theNotificationKindIsPinned() {
        #expect(NotificationKind.browserApproval.rawValue == "browserApproval")
    }
}
