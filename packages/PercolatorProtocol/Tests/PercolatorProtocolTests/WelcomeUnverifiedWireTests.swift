import Foundation
import Testing
@testable import PercolatorProtocol

/// 95 (#561): `Welcome.unverified` tells a local client the person gate counts it as an unverified caller (no redeemed
/// person ticket), so it can say why person-only answers fail. Omitted unless true; tolerant decode.
@Suite(.timeLimit(.minutes(1))) struct WelcomeUnverifiedWireTests {
    static let host = HostID(rawValue: "h")

    private func welcome(_ unverified: Bool?) -> Welcome {
        Welcome(protocolVersion: 95, daemonVersion: "1", hostID: Self.host, snapshot: Snapshot(projects: [], sessions: []), seq: 3, unverified: unverified)
    }

    private func json(_ value: Welcome) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode(_ raw: String) throws -> Welcome {
        try PercolatorJSON.decoder().decode(Welcome.self, from: Data(raw.utf8))
    }

    @Test func trueRoundTripsAndNilIsOmitted() throws {
        let flagged = welcome(true)
        #expect(try decode(json(flagged)) == flagged)
        #expect(try json(flagged).contains(#""unverified":true"#))
        #expect(try !json(welcome(nil)).contains("unverified"))
        #expect(try decode(json(welcome(nil))).unverified == nil)
    }

    @Test func anOlderDaemonsWelcomeAndAMalformedFlagDecodeAsNil() throws {
        let base = #"{"daemonVersion":"1","hostID":"h","protocolVersion":95,"seq":3,"snapshot":{"projects":[],"sessions":[]}"#
        #expect(try decode(base + "}").unverified == nil)
        #expect(try decode(base + #","unverified":"yes"}"#).unverified == nil)
        #expect(try decode(base + #","unverified":false}"#).unverified == false)
    }
}
