import Foundation
import Testing
@testable import PercolatorProtocol

/// Find in a browser tab's page, protocol 257.
@Suite(.timeLimit(.minutes(1))) struct BrowserFindWireTests {
    static let tab = BrowserTabID(host: HostID(rawValue: "h"), local: "b")

    private func json(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    @Test(arguments: [
        (BrowserFindParams(tabID: tab, text: "a b"), #"{"tabID":"h:b","text":"a b"}"#),
        (BrowserFindParams(tabID: tab, text: "a", back: true), #"{"back":true,"tabID":"h:b","text":"a"}"#),
    ])
    func theRequestIsGoldenAndGated(params: BrowserFindParams, golden: String) throws {
        let request = Request.browserFind(params)
        let text = try json(Envelope.request(id: 1, request))
        #expect(text == #"{"id":1,"method":"browser.find","params":\#(golden),"type":"req"}"#)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(text.utf8)) == .request(id: 1, request))
        #expect(ProtocolFeature.refusal(for: request, peerVersion: 256)?.code == .unsupported)
        #expect(ProtocolFeature.refusal(for: request, peerVersion: 257) == nil)
    }

    @Test func theAnswerRoundTrips() throws {
        let envelope = Envelope.response(id: 1, .browserFound(BrowserFound(count: 3, active: 2)))
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json(envelope).utf8)) == envelope)
    }

    /// A plain reload goes as before; an older daemon drops the flag and reloads.
    @Test func aReloadCanIgnoreTheCache() throws {
        #expect(try json(BrowserTabTarget(tabID: Self.tab)) == #"{"tabID":"h:b"}"#)
        let fresh = Request.browserReload(BrowserTabTarget(tabID: Self.tab, ignoringCache: true))
        let text = try json(Envelope.request(id: 1, fresh))
        #expect(text == #"{"id":1,"method":"browser.reload","params":{"ignoringCache":true,"tabID":"h:b"},"type":"req"}"#)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(text.utf8)) == .request(id: 1, fresh))
        #expect(ProtocolFeature.refusal(for: fresh, peerVersion: 256) == nil)
    }

    /// Cut at a whole character, never past what the host takes.
    @Test func longTextIsCut() {
        #expect(BrowserFindParams(tabID: Self.tab, text: "abc").text == "abc")
        let long = BrowserFindParams(tabID: Self.tab, text: String(repeating: "é", count: 600)).text
        #expect(long == String(repeating: "é", count: 512))
    }
}
