import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct PortsWireTests {
    static let session = SessionID(host: HostID(rawValue: "mac"), local: "s")
    static let terminal = TerminalID(host: HostID(rawValue: "mac"), local: "t")
    static let agent = AgentID(host: HostID(rawValue: "mac"), local: "a")

    private static func roundTrip(_ envelope: Envelope) throws -> Envelope {
        try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope))
    }

    @Test func requestsRoundTripWithTheirMethods() throws {
        let target = SessionTarget(sessionID: Self.session)
        let cases: [(Request, String)] = [
            (.portsSubscribe(target), "ports.subscribe"),
            (.portsUnsubscribe(target), "ports.unsubscribe"),
        ]
        for (request, method) in cases {
            #expect(request.method == method)
            let envelope = Envelope.request(id: 3, request)
            #expect(try Self.roundTrip(envelope) == envelope)
        }
    }

    @Test func snapshotWithBothSourceKindsRoundTripsAsAPortsEnvelope() throws {
        let snapshot = PortsSnapshot(sessionID: Self.session, servers: [
            DiscoveredServer(port: 3000, url: "http://localhost:3000", processName: "node", pid: 42, source: .terminal(Self.terminal)),
            DiscoveredServer(port: 8080, url: "http://localhost:8080", processName: "python3", pid: 43, source: .agent(Self.agent)),
        ])
        let envelope = Envelope.ports(snapshot)
        let data = try PercolatorJSON.encoder().encode(envelope)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["type"] as? String == "ports")
        #expect(try Self.roundTrip(envelope) == envelope)
    }

    @Test func portsEnvelopeGoldenJSON() throws {
        let envelope = Envelope.ports(PortsSnapshot(sessionID: Self.session, servers: [
            DiscoveredServer(port: 3000, url: "http://localhost:3000", processName: "node", pid: 42, source: .terminal(Self.terminal)),
            DiscoveredServer(port: 8080, url: "http://localhost:8080", processName: "python3", pid: 43, source: .agent(Self.agent)),
        ]))
        let json = String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
        #expect(json == #"{"payload":{"servers":[{"pid":42,"port":3000,"processName":"node","source":{"terminal":"mac:t"},"#
            + #""url":"http://localhost:3000"},{"pid":43,"port":8080,"processName":"python3","source":{"agent":"mac:a"},"#
            + #""url":"http://localhost:8080"}],"sessionID":"mac:s"},"type":"ports"}"#)
        #expect(try Self.roundTrip(envelope) == envelope)
    }

    @Test func emptyServersRoundTrip() throws {
        let envelope = Envelope.ports(PortsSnapshot(sessionID: Self.session, servers: []))
        #expect(try Self.roundTrip(envelope) == envelope)
    }

    @Test func acceptedAnswersASubscribe() throws {
        let envelope = Envelope.response(id: 4, .accepted)
        #expect(try Self.roundTrip(envelope) == envelope)
    }

    @Test func unknownOrGarbledSourceFailsToDecode() {
        let decoder = PercolatorJSON.decoder()
        for json in [#"{"unknown":"x"}"#, #"{"terminal":42}"#, #"{}"#, #""terminal""#] {
            #expect(throws: (any Error).self) { try decoder.decode(ServerSource.self, from: Data(json.utf8)) }
        }
    }

    @Test func sourceWithBothKeysFailsToDecode() {
        let json = #"{"terminal":"mac:t","agent":"mac:a"}"#
        #expect(throws: (any Error).self) { try PercolatorJSON.decoder().decode(ServerSource.self, from: Data(json.utf8)) }
    }

    @Test func sourceWithNoKnownKeyFailsToDecode() {
        for json in [#"{}"#, #"{"browser":"mac:b"}"#] {
            #expect(throws: (any Error).self) { try PercolatorJSON.decoder().decode(ServerSource.self, from: Data(json.utf8)) }
        }
    }

    @Test func eachSourceKindDecodesFromItsOneKey() throws {
        let decoder = PercolatorJSON.decoder()
        #expect(try decoder.decode(ServerSource.self, from: Data(#"{"terminal":"mac:t"}"#.utf8)) == .terminal(Self.terminal))
        #expect(try decoder.decode(ServerSource.self, from: Data(#"{"agent":"mac:a"}"#.utf8)) == .agent(Self.agent))
    }
}
