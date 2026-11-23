import Foundation
import Testing
@testable import PercolatorProtocol

/// #701: `session.list` / `session.send` let an agent message other sessions; the hop guard holds runaway chains for the person.
@Suite(.timeLimit(.minutes(1))) struct SessionMessagingWireTests {
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    private let other = SessionID(host: HostID(rawValue: "h"), local: "t")
    private let project = ProjectID(host: HostID(rawValue: "h"), local: "p")

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    private func digestJSON(_ local: String, extra: String = "") -> String {
        #"{"id":"h:\#(local)","name":"n","projectID":"h:p","projectName":"P","status":"idle"\#(extra)}"#
    }

    @Test func theRequestsArePinnedByGoldenJSON() throws {
        let list = Envelope.request(id: 1, .sessionList(SessionListParams(sessionID: session)))
        let listText = try json(list)
        #expect(listText == #"{"id":1,"method":"session.list","params":{"sessionID":"h:s"},"type":"req"}"#)
        #expect(try decode(Envelope.self, listText) == list)

        let send = Envelope.request(id: 2, .sessionSend(SessionSendParams(sessionID: session, to: other, text: "hi")))
        let sendText = try json(send)
        #expect(sendText == #"{"id":2,"method":"session.send","params":{"sessionID":"h:s","text":"hi","to":"h:t"},"type":"req"}"#)
        #expect(try decode(Envelope.self, sendText) == send)

        let answer = Envelope.request(id: 3, .heldMessageAnswer(HeldMessageAnswerParams(messageID: "m", release: true)))
        let answerText = try json(answer)
        #expect(answerText == #"{"id":3,"method":"session.heldMessage.answer","params":{"messageID":"m","release":true},"type":"req"}"#)
        #expect(try decode(Envelope.self, answerText) == answer)
    }

    @Test func aSendWithoutTextFails() {
        #expect(throws: DecodingError.self) { try decode(SessionSendParams.self, #"{"sessionID":"h:s","to":"h:t"}"#) }
    }

    @Test func theResultsRoundTrip() throws {
        let digests = SessionDigests(sessions: [
            SessionDigest(id: session, name: "n", projectID: project, projectName: "P", status: .running, isChild: true)
        ])
        let digestsResponse = Envelope.response(id: 1, .sessionDigests(digests))
        #expect(try decode(Envelope.self, try json(digestsResponse)) == digestsResponse)
        let sent = Envelope.response(id: 2, .sessionSent(SessionSent(status: .held, reason: "3 hops")))
        let text = try json(sent)
        #expect(text.contains(#""sessionSent""#))
        #expect(try decode(Envelope.self, text) == sent)
    }

    @Test func theEventsRoundTrip() throws {
        let held = HeldSessionMessage(id: "m", from: session, fromName: "a", to: other, toName: "b", excerpt: "e", reason: "r")
        let heldEvent = Envelope.event(SequencedEvent(seq: 1, event: .heldMessageHeld(held)))
        let heldText = try json(heldEvent)
        #expect(heldText.contains(#""event":"session.messageHeld""#))
        #expect(try decode(Envelope.self, heldText) == heldEvent)
        let resolved = Envelope.event(SequencedEvent(seq: 2, event: .heldMessageResolved("m")))
        let resolvedText = try json(resolved)
        #expect(resolvedText.contains(#""event":"session.messageHeld.resolved""#))
        #expect(try decode(Envelope.self, resolvedText) == resolved)
    }

    @Test func digestsDecodeLossyDroppingABadEntry() throws {
        let text = #"{"sessions":[\#(digestJSON("a")),{"id":"h:bad"},\#(digestJSON("b"))]}"#
        let decoded = try decode(SessionDigests.self, text)
        #expect(decoded.sessions.map(\.id.local) == ["a", "b"])
    }

    @Test func aDigestReadsMalformedOptionalsAsNil() throws {
        let text = digestJSON("a", extra: #","outcome":"x","git":7,"isChild":"yes""#)
        let digest = try decode(SessionDigest.self, text)
        #expect(digest.outcome == nil && digest.git == nil && digest.isChild == nil)
        #expect(digest.name == "n")
    }

    @Test func anUnknownSendStatusReadsUnknown() throws {
        #expect(try decode(SessionSent.self, #"{"status":"teleported"}"#).status == .unknown)
        #expect(try decode(SessionSent.self, #"{"status":"queued"}"#) == SessionSent(status: .queued))
    }
}
