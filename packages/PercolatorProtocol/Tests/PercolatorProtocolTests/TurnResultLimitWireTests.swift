import Foundation
@testable import PercolatorProtocol
import Testing

/// 155 (#1079): `TurnResult.hitLimit`, set by the provider when the turn ended on a usage limit; optional, tolerant,
/// omitted unless true.
@Suite(.timeLimit(.minutes(1))) struct TurnResultLimitWireTests {
    private static let base = #""isError":true,"subtype":"error","text":"t""#

    @Test func hitLimitRoundTripsAndIsOmittedUnlessTrue() throws {
        let limited = TurnResult(isError: true, subtype: "error", text: nil, durationMs: nil, costUSD: nil, hitLimit: true)
        #expect(try HistoryStoreWireTests.encoded(limited) == #"{"hitLimit":true,"isError":true,"subtype":"error"}"#)
        #expect(try HistoryStoreWireTests.decode(TurnResult.self, HistoryStoreWireTests.encoded(limited)) == limited)
        let plain = TurnResult(isError: true, subtype: "error", text: nil, durationMs: nil, costUSD: nil)
        #expect(plain.hitLimit == nil)
        #expect(try HistoryStoreWireTests.encoded(plain) == #"{"isError":true,"subtype":"error"}"#)
    }

    @Test(arguments: ["false", #""yes""#, "1", "null"]) func anythingButTrueDecodesNil(value: String) throws {
        let result = try HistoryStoreWireTests.decode(TurnResult.self, "{\(Self.base),\"hitLimit\":\(value)}")
        #expect(result.hitLimit == nil)
        #expect(result.text == "t")
    }

    @Test func anOlderResultDecodesWithoutIt() throws {
        #expect(try HistoryStoreWireTests.decode(TurnResult.self, "{\(Self.base)}").hitLimit == nil)
    }
}
