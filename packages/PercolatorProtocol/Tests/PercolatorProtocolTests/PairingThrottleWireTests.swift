import Foundation
import Testing
@testable import PercolatorProtocol

/// 96 (#524, ADR 0007): `PairingInfo.quiet` asks clients not to notify (too many prompts this hour), and
/// `pairingPaused` refuses a source that is cooling down after a denied, expired or dropped pairing.
@Suite(.timeLimit(.minutes(1))) struct PairingThrottleWireTests {
    private func info(_ quiet: Bool?) -> PairingInfo {
        PairingInfo(id: "p1", code: "042517", deviceName: "iPhone", expiresAt: Date(timeIntervalSince1970: 300), quiet: quiet)
    }

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode(_ raw: String) throws -> PairingInfo {
        try PercolatorJSON.decoder().decode(PairingInfo.self, from: Data(raw.utf8))
    }

    @Test func quietRoundTripsAndNilIsOmitted() throws {
        #expect(try decode(json(info(true))) == info(true))
        #expect(try json(info(true)).contains(#""quiet":true"#))
        #expect(try !json(info(nil)).contains("quiet"))
        #expect(try decode(json(info(nil))).quiet == nil)
    }

    @Test func anOlderDaemonsInfoAndAMalformedFlagDecodeAsNil() throws {
        let base = #"{"code":"042517","deviceName":"iPhone","expiresAt":"1970-01-01T00:05:00.000Z","id":"p1""#
        #expect(try decode(base + "}") == info(nil))
        #expect(try decode(base + #","quiet":"yes"}"#).quiet == nil)
        #expect(try decode(base + #","quiet":false}"#).quiet == false)
    }

    @Test func pairingPausedRoundTripsAndAnOlderPeerReadsItAsInternalError() throws {
        let error = ProtocolError(code: .pairingPaused, message: "m")
        #expect(try json(error) == #"{"code":"pairingPaused","message":"m"}"#)
        #expect(try PercolatorJSON.decoder().decode(ProtocolError.self, from: Data(json(error).utf8)) == error)
        #expect(ProtocolError.Code(rawValue: "pairingPaused") == .pairingPaused)
    }
}
