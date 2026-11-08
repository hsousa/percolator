import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct TopicTests {
    static let session = SessionID(host: HostID(rawValue: "mac"), local: "s-1")

    private func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    @Test func wireFormIsSessionPrefixedQualifiedID() throws {
        let topic = Topic.session(Self.session)
        #expect(topic.description == "session:mac:s-1")
        #expect(Topic(string: "session:mac:s-1") == topic)
        #expect(try roundTrip(Envelope.request(id: 1, .sub(topic))) == Envelope.request(id: 1, .sub(topic)))
    }

    @Test func rejectsUnknownOrMalformedTopics() {
        for bad in ["", "session:", "session:mac", "agent:mac:a-1", "mac:s-1", "session:mac:"] {
            #expect(Topic(string: bad) == nil, "\(bad)")
        }
        let data = Data(#"["agent:mac:a-1"]"#.utf8)
        #expect(throws: (any Error).self) { try PercolatorJSON.decoder().decode([Topic].self, from: data) }
    }

    @Test func subRequestsRoundTripThroughTheEnvelope() throws {
        for request in [Request.sub(.session(Self.session)), .unsub(.session(Self.session))] {
            let envelope = Envelope.request(id: 9, request)
            #expect(try roundTrip(envelope) == envelope)
        }
    }

    @Test func malformedTopicInARequestFailsToDecode() {
        let json = Data(#"{"type":"req","id":1,"method":"sub","params":"nope"}"#.utf8)
        #expect(throws: (any Error).self) { try PercolatorJSON.decoder().decode(Envelope.self, from: json) }
    }
}
