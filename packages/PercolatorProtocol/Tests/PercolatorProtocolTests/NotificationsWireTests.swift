import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct NotificationsWireTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s1")
    static let agent = AgentID(host: HostID(rawValue: "h"), local: "a")

    static let subscribe = NotificationsSubscribeParams(kinds: [.waiting, .finished], viewing: [session])
    /// Every optional set, so field-surface pins see every key.
    static let sample = HostNotification(
        id: "n1", sessionID: session, kind: .waiting,
        approval: HostNotificationApproval(agent: agent, request: "r1"),
        limitKind: .weekly, resetsAt: Date(timeIntervalSince1970: 0),
        terminalID: terminal, title: "t", body: "b", agentID: agent
    )
    static let terminal = TerminalID(host: HostID(rawValue: "h"), local: "t1")

    private static func roundTrip(_ envelope: Envelope) throws -> Envelope {
        try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope))
    }

    @Test func subscribeRequestRoundTripsWithItsMethod() throws {
        let request = Request.notificationsSubscribe(Self.subscribe)
        #expect(request.method == "notifications.subscribe")
        let envelope = Envelope.request(id: 3, request)
        #expect(try Self.roundTrip(envelope) == envelope)
    }

    @Test func notificationEnvelopeRoundTripsWithItsType() throws {
        let envelope = Envelope.notification(Self.sample)
        let data = try PercolatorJSON.encoder().encode(envelope)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["type"] as? String == "notification")
        #expect(try Self.roundTrip(envelope) == envelope)
    }

    @Test func notificationWithAllOptionalsNilRoundTrips() throws {
        let bare = HostNotification(id: "n2", sessionID: Self.session, kind: .finished, approval: nil, limitKind: nil, resetsAt: nil)
        let envelope = Envelope.notification(bare)
        #expect(try Self.roundTrip(envelope) == envelope)
        let object = try #require(try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(bare)) as? [String: Any])
        #expect(Set(object.keys) == ["id", "kind", "sessionID"])
    }

    @Test func subscribeGoldenJSON() throws {
        let json = String(decoding: try PercolatorJSON.encoder().encode(Self.subscribe), as: UTF8.self)
        #expect(json == #"{"kinds":["waiting","finished"],"viewing":["h:s1"]}"#)
        let decoded = try PercolatorJSON.decoder().decode(NotificationsSubscribeParams.self, from: Data(json.utf8))
        #expect(decoded == Self.subscribe)
    }

    /// 226 (#1454): the agents whose tabs show; absent = every agent, malformed never reads as that.
    @Test func viewingAgentsGoldenJSON() throws {
        let agent = AgentID(host: Self.session.host, local: "a")
        let params = NotificationsSubscribeParams(kinds: [.waiting], viewed: ViewedAgents(sessions: [Self.session], agents: [agent]))
        let json = String(decoding: try PercolatorJSON.encoder().encode(params), as: UTF8.self)
        #expect(json == #"{"kinds":["waiting"],"viewing":["h:s1"],"viewingAgents":["h:a"]}"#)
        #expect(try PercolatorJSON.decoder().decode(NotificationsSubscribeParams.self, from: Data(json.utf8)) == params)
        #expect(throws: DecodingError.self) {
            try PercolatorJSON.decoder().decode(
                NotificationsSubscribeParams.self, from: Data(#"{"kinds":["waiting"],"viewing":["h:s1"],"viewingAgents":7}"#.utf8))
        }
    }

    @Test func viewedAgentsCoverOnlyWhatShows() {
        let (one, two) = (AgentID(host: Self.session.host, local: "a"), AgentID(host: Self.session.host, local: "b"))
        let elsewhere = SessionID(host: Self.session.host, local: "other")
        let whole: ViewedAgents = [Self.session]
        #expect(whole.covers(Self.session, agent: one) && whole.covers(Self.session, agent: nil))
        #expect(!whole.covers(elsewhere, agent: one))
        let tab = ViewedAgents(sessions: [Self.session], agents: [one])
        #expect(tab.covers(Self.session, agent: one) && !tab.covers(Self.session, agent: two))
        #expect(tab.covers(Self.session, agent: nil), "a terminal's news is the session's")
        #expect(!tab.covers(elsewhere, agent: one))
    }

    @Test func unknownKindsAreDroppedKnownKept() throws {
        let json = #"{"kinds":["waiting","bogus","limitReset"],"viewing":[]}"#
        let decoded = try PercolatorJSON.decoder().decode(NotificationsSubscribeParams.self, from: Data(json.utf8))
        #expect(decoded.kinds == [.waiting, .limitReset])
    }

    @Test func nonStringKindsAreDroppedLikeUnknownOnes() throws {
        let decoded = try PercolatorJSON.decoder().decode(
            NotificationsSubscribeParams.self, from: Data(#"{"kinds":[1,"waiting",null]}"#.utf8))
        #expect(decoded.kinds == [.waiting])
    }

    @Test func missingKindsKeyFailsDecode() {
        #expect(throws: DecodingError.self) {
            try PercolatorJSON.decoder().decode(NotificationsSubscribeParams.self, from: Data(#"{"viewing":[]}"#.utf8))
        }
    }

    @Test func notificationDecodesFromHandWrittenJSONWithOptionalsAbsent() throws {
        let json = #"{"id":"n3","sessionID":"h:s1","kind":"stopped"}"#
        let decoded = try PercolatorJSON.decoder().decode(HostNotification.self, from: Data(json.utf8))
        #expect(decoded == HostNotification(id: "n3", sessionID: Self.session, kind: .stopped))
        #expect(decoded.approval == nil && decoded.limitKind == nil && decoded.resetsAt == nil)
    }

    @Test func notificationDecodesFromHandWrittenJSONWithOptionalsPresent() throws {
        let json = """
        {"id":"n4","sessionID":"h:s1","kind":"waiting","approval":{"agent":"h:a","request":"r1"},\
        "limitKind":"weekly","resetsAt":"1970-01-01T00:00:00Z"}
        """
        let decoded = try PercolatorJSON.decoder().decode(HostNotification.self, from: Data(json.utf8))
        #expect(decoded.approval == HostNotificationApproval(agent: Self.agent, request: "r1"))
        #expect(decoded.limitKind == .weekly)
        #expect(decoded.resetsAt == Date(timeIntervalSince1970: 0))
    }

    @Test func terminalNotificationGoldenJSON() throws {
        let note = HostNotification(
            id: "n6", sessionID: Self.session, kind: .terminal, terminalID: Self.terminal, title: "Build", body: "done; ok")
        let json = String(decoding: try PercolatorJSON.encoder().encode(note), as: UTF8.self)
        #expect(json == #"{"body":"done; ok","id":"n6","kind":"terminal","sessionID":"h:s1","terminalID":"h:t1","title":"Build"}"#)
        #expect(try PercolatorJSON.decoder().decode(HostNotification.self, from: Data(json.utf8)) == note)
        let envelope = Envelope.notification(note)
        #expect(try Self.roundTrip(envelope) == envelope)
    }

    @Test func terminalNotificationWithoutTitleOrBodyRoundTrips() throws {
        let note = HostNotification(id: "n7", sessionID: Self.session, kind: .terminal, terminalID: Self.terminal)
        let object = try #require(try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(note)) as? [String: Any])
        #expect(Set(object.keys) == ["id", "kind", "sessionID", "terminalID"])
        let decoded = try PercolatorJSON.decoder().decode(HostNotification.self, from: PercolatorJSON.encoder().encode(note))
        #expect(decoded == note && decoded.title == nil && decoded.body == nil)
    }

    @Test func oldShapeNotificationDecodesWithNewFieldsNil() throws {
        let json = #"{"id":"n8","sessionID":"h:s1","kind":"finished"}"#
        let decoded = try PercolatorJSON.decoder().decode(HostNotification.self, from: Data(json.utf8))
        #expect(decoded.terminalID == nil && decoded.title == nil && decoded.body == nil)
    }

    @Test func subscribeKeepsTerminalDropsUnknownKinds() throws {
        let json = #"{"kinds":["terminal","bogus","waiting",7],"viewing":[]}"#
        let decoded = try PercolatorJSON.decoder().decode(NotificationsSubscribeParams.self, from: Data(json.utf8))
        #expect(decoded.kinds == [.terminal, .waiting])
        let rt = try PercolatorJSON.decoder().decode(
            NotificationsSubscribeParams.self, from: PercolatorJSON.encoder().encode(NotificationsSubscribeParams(kinds: [.terminal])))
        #expect(rt.kinds == [.terminal])
    }

    @Test func notificationWithUnknownKindFailsDecode() {
        let json = #"{"id":"n5","sessionID":"h:s1","kind":"bogus"}"#
        #expect(throws: DecodingError.self) {
            try PercolatorJSON.decoder().decode(HostNotification.self, from: Data(json.utf8))
        }
    }

    @Test func missingViewingDecodesEmpty() throws {
        let decoded = try PercolatorJSON.decoder().decode(NotificationsSubscribeParams.self, from: Data(#"{"kinds":["stopped"]}"#.utf8))
        #expect(decoded.kinds == [.stopped])
        #expect(decoded.viewing.isEmpty)
    }

    @Test func emptyKindsMeansUnsubscribe() throws {
        let decoded = try PercolatorJSON.decoder().decode(NotificationsSubscribeParams.self, from: Data(#"{"kinds":[]}"#.utf8))
        #expect(decoded.kinds.isEmpty)
    }

    @Test func acceptedAnswersASubscribe() throws {
        let envelope = Envelope.response(id: 4, .accepted)
        #expect(try Self.roundTrip(envelope) == envelope)
    }
}
