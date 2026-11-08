import Foundation
import Testing

@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct HelloTokenTests {
    @Test func toolHelloWithTokenRoundTrips() throws {
        let hello = Hello(protocolVersion: 55, clientKind: .tool, token: "abc")
        let data = try PercolatorJSON.encoder().encode(hello)
        let decoded = try PercolatorJSON.decoder().decode(Hello.self, from: data)
        #expect(decoded == hello)
        #expect(decoded.token == "abc")
        #expect(decoded.clientKind == .tool)
    }

    @Test func missingTokenDecodesToNil() throws {
        let json = Data(#"{"protocolVersion":55,"clientKind":"mac"}"#.utf8)
        let decoded = try PercolatorJSON.decoder().decode(Hello.self, from: json)
        #expect(decoded.token == nil)
    }

    @Test func unknownExtraFieldStillDecodes() throws {
        let json = Data(#"{"protocolVersion":55,"clientKind":"tool","token":"t","future":{"a":1}}"#.utf8)
        let decoded = try PercolatorJSON.decoder().decode(Hello.self, from: json)
        #expect(decoded.token == "t")
        #expect(decoded.clientKind == .tool)
    }

    @Test func toolKindDecodes() throws {
        let kind = try PercolatorJSON.decoder().decode(ClientKind.self, from: Data(#""tool""#.utf8))
        #expect(kind == .tool)
    }

    @Test func nilTokenIsOmittedOnTheWire() throws {
        let data = try PercolatorJSON.encoder().encode(Hello(protocolVersion: 55, clientKind: .mac))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["token"] == nil)
    }
}
