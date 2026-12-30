import Foundation
import Testing
@testable import PercolatorProtocol

/// The agent's cursor on a browser page (#1682), protocol 263.
@Suite(.timeLimit(.minutes(1))) struct BrowserAgentPointerWireTests {
    static let tab = BrowserTabID(host: HostID(rawValue: "h"), local: "b")

    private func json(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    @Test(arguments: BrowserAgentPointer.Kind.allCases) func theEventIsGolden(kind: BrowserAgentPointer.Kind) throws {
        let pointer = try #require(BrowserAgentPointer(kind: kind, x: 0.25, y: 0.5))
        let event = BrowserAgentPointerEvent(sessionID: SessionID(host: Self.tab.host, local: "s"), tabID: Self.tab, pointer: pointer)
        #expect(try json(event) == #"{"pointer":{"kind":"\#(kind.rawValue)","x":0.25,"y":0.5},"sessionID":"h:s","tabID":"h:b"}"#)
        let envelope = Envelope.event(SequencedEvent(seq: 1, event: .browserAgentPointer(event)))
        #expect(try decode(Envelope.self, json(envelope)) == envelope)
    }

    @Test func aPlaceIsAlwaysOnThePage() throws {
        #expect(BrowserAgentPointer(kind: .move, x: -3, y: 7) == BrowserAgentPointer(kind: .move, x: 0, y: 1))
        #expect(try decode(BrowserAgentPointer.self, #"{"kind":"move","x":-3,"y":7}"#) == BrowserAgentPointer(kind: .move, x: 0, y: 1))
        for bad in [Double.nan, .infinity, -.infinity] {
            #expect(BrowserAgentPointer(kind: .move, x: bad, y: 0) == nil)
            #expect(BrowserAgentPointer(kind: .move, x: 0, y: bad) == nil)
        }
    }

    @Test func aDecodedPlaceIsFinite() {
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        #expect(throws: DecodingError.self) {
            try decoder.decode(BrowserAgentPointer.self, from: Data(#"{"kind":"move","x":"inf","y":0}"#.utf8))
        }
    }

    /// A cursor never costs the agent its action.
    @Test(arguments: [#"{"kind":"dance","x":0,"y":0}"#, #"{"kind":"move","x":"a","y":0}"#, #"{"kind":"move","x":0}"#, "7", "null"])
    func aMalformedPointerLeavesTheCallAlone(pointer: String) throws {
        let call = try decode(BrowserCdpParams.self, #"{"tabID":"h:b","method":"A.b","pointer":\#(pointer)}"#)
        #expect(call == BrowserCdpParams(tabID: Self.tab, method: "A.b"))
    }

    @Test func aCallCarriesItsPointerAndOmitsNone() throws {
        let call = BrowserCdpParams(tabID: Self.tab, method: "A.b", pointer: BrowserAgentPointer(kind: .click, x: 0.5, y: 1))
        #expect(try json(call) == #"{"method":"A.b","pointer":{"kind":"click","x":0.5,"y":1},"tabID":"h:b"}"#)
        #expect(try decode(BrowserCdpParams.self, json(call)) == call)
        #expect(try json(BrowserCdpParams(tabID: Self.tab, method: "A.b")) == #"{"method":"A.b","tabID":"h:b"}"#)
    }

    @Test func anAnswerSaysOnlyThatItWaited() throws {
        #expect(try json(BrowserCdpResult(waited: true)) == #"{"waited":true}"#)
        #expect(try json(BrowserCdpResult()) == "{}")
        #expect(try decode(BrowserCdpResult.self, #"{"waited":true}"#).waited == true)
        #expect(try decode(BrowserCdpResult.self, #"{"error":{"message":"m"},"waited":"x"}"#) == BrowserCdpResult(error: BrowserCdpError(code: nil, message: "m")))
    }

    @Test func nearIsTheSamePlaceOnBothAxes() throws {
        let at = try #require(BrowserAgentPointer(kind: .move, x: 0.5, y: 0.5))
        #expect(try at.isNear(#require(BrowserAgentPointer(kind: .click, x: 0.503, y: 0.497))))
        #expect(try !at.isNear(#require(BrowserAgentPointer(kind: .click, x: 0.51, y: 0.5))))
        #expect(try !at.isNear(#require(BrowserAgentPointer(kind: .click, x: 0.5, y: 0.51))))
    }
}
