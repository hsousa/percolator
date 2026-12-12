import Foundation
import Testing
@testable import PercolatorProtocol

/// `session.runSetup` (ADR 0047): re-runs a session's worktree setup. Added in 191; answered with the existing `.session` result.
@Suite(.timeLimit(.minutes(1))) struct SessionRunSetupWireTests {
    private func json(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting.insert(.sortedKeys)
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    @Test func requestGolden() throws {
        let envelope = Envelope.request(id: 7, .sessionRunSetup(SessionTarget(sessionID: try decode(SessionID.self, #""h:s""#))))
        let golden = #"{"id":7,"method":"session.runSetup","params":{"sessionID":"h:s"},"type":"req"}"#
        #expect(try json(envelope) == golden)
        #expect(try decode(Envelope.self, golden) == envelope)
        #expect(!ProtocolFeature.isSupported(method: "session.runSetup", byPeer: 190))
        #expect(ProtocolFeature.isSupported(method: "session.runSetup", byPeer: 191))
    }
}
