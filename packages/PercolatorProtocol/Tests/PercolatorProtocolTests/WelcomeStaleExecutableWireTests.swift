import Foundation
import Testing
@testable import PercolatorProtocol

/// 174 (#1259): `Welcome.staleExecutable` = the local daemon runs from an executable that is gone or sits in an
/// updater's unpacked copy, so the app restarts it. Only `true` kept (anything else nil), omitted unless true.
@Suite(.timeLimit(.minutes(1))) struct WelcomeStaleExecutableWireTests {
    private func welcome(_ stale: Bool?) -> Welcome {
        Welcome(
            protocolVersion: 174, daemonVersion: "1", hostID: HostID(rawValue: "h"), snapshot: Snapshot(projects: [], sessions: []), seq: 3,
            staleExecutable: stale
        )
    }

    private func json(_ value: Welcome) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode(_ raw: String) throws -> Welcome {
        try PercolatorJSON.decoder().decode(Welcome.self, from: Data(raw.utf8))
    }

    @Test func trueRoundTripsAndAnythingElseIsOmitted() throws {
        let stale = welcome(true)
        #expect(try decode(json(stale)) == stale)
        #expect(try json(stale).contains(#""staleExecutable":true"#))
        #expect(try !json(welcome(nil)).contains("staleExecutable"))
        #expect(try !json(welcome(false)).contains("staleExecutable"))
        #expect(welcome(false).staleExecutable == nil)
    }

    @Test func anOlderDaemonsWelcomeFalseAndAMalformedFlagDecodeAsNil() throws {
        let base = #"{"daemonVersion":"1","hostID":"h","protocolVersion":174,"seq":3,"snapshot":{"projects":[],"sessions":[]}"#
        #expect(try decode(base + "}").staleExecutable == nil)
        #expect(try decode(base + #","staleExecutable":"yes"}"#).staleExecutable == nil)
        #expect(try decode(base + #","staleExecutable":false}"#).staleExecutable == nil)
        #expect(try decode(base + #","staleExecutable":true}"#).staleExecutable == true)
    }
}
