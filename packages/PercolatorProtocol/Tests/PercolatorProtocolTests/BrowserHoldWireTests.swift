import Foundation
import Testing
@testable import PercolatorProtocol

/// The person holding a browser tab (#1680), protocol 261.
@Suite(.timeLimit(.minutes(1))) struct BrowserHoldWireTests {
    static let tab = BrowserTabID(host: HostID(rawValue: "h"), local: "b")

    private func json(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    @Test(arguments: [true, false]) func theRequestIsGoldenAndGated(held: Bool) throws {
        let request = Request.browserSetHeld(BrowserSetHeldParams(tabID: Self.tab, held: held))
        let text = try json(Envelope.request(id: 1, request))
        #expect(text == #"{"id":1,"method":"browser.setHeld","params":{"held":\#(held),"tabID":"h:b"},"type":"req"}"#)
        #expect(try decode(Envelope.self, text) == .request(id: 1, request))
        #expect(ProtocolFeature.refusal(for: request, peerVersion: 260)?.code == .unsupported)
        #expect(ProtocolFeature.refusal(for: request, peerVersion: 261) == nil)
    }

    /// What to do must be there: never a hold or a hand-back by accident.
    @Test func aRequestWithoutHeldFails() {
        #expect(throws: DecodingError.self) { try decode(BrowserSetHeldParams.self, #"{"tabID":"h:b"}"#) }
    }

    @Test func aTabsHoldIsOptionalAndTolerant() throws {
        let tab = BrowserTab(id: Self.tab, url: "", held: true)
        #expect(try json(tab) == #"{"held":true,"id":"h:b","url":""}"#)
        #expect(try decode(BrowserTab.self, json(tab)) == tab)
        #expect(try decode(BrowserTab.self, #"{"id":"h:b","url":""}"#).held == nil)
        #expect(try decode(BrowserTab.self, #"{"id":"h:b","url":"","held":"yes"}"#).held == nil)
    }

    /// Anything but a plain `true` is a call that may act.
    @Test func aCdpCallReadsOnlyWhenItSaysSo() throws {
        let call = BrowserCdpParams(tabID: Self.tab, method: "Runtime.evaluate", reads: true)
        #expect(try json(call) == #"{"method":"Runtime.evaluate","reads":true,"tabID":"h:b"}"#)
        #expect(try decode(BrowserCdpParams.self, json(call)) == call)
        for value in [#""#, #","reads":"true""#, #","reads":1"#] {
            #expect(try decode(BrowserCdpParams.self, #"{"method":"Runtime.evaluate","tabID":"h:b"\#(value)}"#).reads == nil, "\(value)")
        }
    }

    @Test func theErrorCodeRoundTrips() throws {
        let error = ProtocolError(code: .browserHeld, message: "m")
        #expect(try decode(ProtocolError.self, json(error)) == error)
    }
}
