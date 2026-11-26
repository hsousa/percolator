import Foundation
@testable import PercolatorProtocol
import Testing

/// 147 (#869): `TurnResult.endedAt` and `cacheTTL` (optional, tolerant) and `ProtocolError.Code.conversationUnavailable`.
@Suite(.timeLimit(.minutes(1))) struct HistoryStoreWireTests {
    static func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    static func encoded(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private static let base = #""isError":false,"subtype":"success""#

    @Test func endedAtAndCacheTTLRoundTripAndAreOmittedWhenNil() throws {
        let result = TurnResult(
            isError: false, subtype: "success", text: nil, durationMs: nil, costUSD: nil,
            endedAt: Date(timeIntervalSince1970: 0.25), cacheTTL: 300
        )
        #expect(try Self.encoded(result) == #"{"cacheTTL":300,"endedAt":"1970-01-01T00:00:00.250Z","isError":false,"subtype":"success"}"#)
        #expect(try Self.decode(TurnResult.self, Self.encoded(result)) == result)
        let plain = TurnResult(isError: false, subtype: "success", text: nil, durationMs: nil, costUSD: nil)
        #expect(try Self.encoded(plain) == #"{"isError":false,"subtype":"success"}"#)
    }

    @Test(arguments: [#""x""#, "0", "-3", "1.5", "null"]) func aBadCacheTTLDecodesNil(value: String) throws {
        let result = try Self.decode(TurnResult.self, "{\(Self.base),\"text\":\"t\",\"cacheTTL\":\(value)}")
        #expect(result.cacheTTL == nil)
        #expect(result.text == "t")
    }

    @Test(arguments: ["5", #""nope""#]) func aBadEndedAtDecodesNil(value: String) throws {
        let result = try Self.decode(TurnResult.self, "{\(Self.base),\"text\":\"t\",\"cacheTTL\":60,\"endedAt\":\(value)}")
        #expect(result.endedAt == nil)
        #expect(result.cacheTTL == 60)
        #expect(result.text == "t")
    }

    @Test func conversationUnavailableIsAWireString() throws {
        #expect(try Self.encoded([ProtocolError.Code.conversationUnavailable]) == #"["conversationUnavailable"]"#)
        #expect(try Self.decode([ProtocolError.Code].self, #"["conversationUnavailable"]"#) == [.conversationUnavailable])
    }
}
