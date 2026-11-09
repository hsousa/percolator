import Foundation
import Testing
@testable import PercolatorProtocol

/// 76 (#318): `browser.cdp` and its answer; a hostile call (bad method, non-object or oversize params) never decodes.
@Suite(.timeLimit(.minutes(1))) struct BrowserCdpWireTests {
    static let tab = BrowserTabID(host: HostID(rawValue: "h"), local: "b")

    private func roundTrip<T: Codable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    private func request(_ params: String) -> Data {
        Data(#"{"id":1,"method":"browser.cdp","params":\#(params),"type":"req"}"#.utf8)
    }

    @Test func theCallShipsFromVersion76() {
        #expect(ProtocolVersion.current >= 76)
    }

    @Test func theRequestRoundTripsAndKeepsItsMethodString() throws {
        let call = Request.browserCdp(BrowserCdpParams(tabID: Self.tab, method: "Runtime.evaluate", params: .object(["expression": .string("1+1")])))
        #expect(call.method == "browser.cdp")
        #expect(try roundTrip(Envelope.request(id: 3, call)) == .request(id: 3, call))
        let bare = Request.browserCdp(BrowserCdpParams(tabID: Self.tab, method: "Page.getLayoutMetrics"))
        let raw = String(decoding: try PercolatorJSON.encoder().encode(Envelope.request(id: 4, bare)), as: UTF8.self)
        #expect(raw.contains(#""params":{"method":"Page.getLayoutMetrics","tabID":"h:b"}"#), "\(raw)")
    }

    @Test func theAnswerRoundTripsWithAResultOrACdpError() throws {
        for answer in [BrowserCdpResult(result: .object(["result": .object([:])])), BrowserCdpResult(error: BrowserCdpError(code: -32000, message: "rate limited"))] {
            let response = Response.browserCdp(answer)
            #expect(try roundTrip(Envelope.response(id: 3, response)) == .response(id: 3, response))
        }
        let raw = String(decoding: try PercolatorJSON.encoder().encode(Envelope.response(id: 3, .browserCdp(BrowserCdpResult(result: .object([:]))))), as: UTF8.self)
        #expect(raw.contains(#""kind":"browserCdp""#), "\(raw)")
    }

    @Test(arguments: [
        #"{"tabID":"h:b","method":"Runtime.evaluate","params":[1]}"#,
        #"{"tabID":"h:b","method":"Runtime.evaluate","params":"x"}"#,
        #"{"tabID":"h:b","method":"Runtime.evaluate","params":7}"#,
        #"{"tabID":"h:b","method":""}"#,
        #"{"tabID":"h:b","method":"Runtime evaluate"}"#,
        #"{"tabID":"h:b","method":"evaluate"}"#,
        #"{"tabID":"h:b","method":".evaluate"}"#,
        #"{"tabID":"h:b","method":"Runtime.évaluer"}"#,
        #"{"tabID":"h:b","method":5}"#,
        #"{"method":"Runtime.evaluate"}"#,
    ])
    func aHostileCallNeverDecodes(params: String) {
        #expect(throws: (any Error).self) { try PercolatorJSON.decoder().decode(Envelope.self, from: request(params)) }
    }

    @Test func paramsOverTheCapNeverDecode() throws {
        let fits = String(repeating: "x", count: BrowserCdpParams.maxParamsBytes - 64)
        let over = String(repeating: "x", count: BrowserCdpParams.maxParamsBytes)
        let decoded = try PercolatorJSON.decoder().decode(
            Envelope.self, from: request(#"{"tabID":"h:b","method":"Runtime.evaluate","params":{"expression":"\#(fits)"}}"#))
        guard case .request(_, .browserCdp(let params)) = decoded else { Issue.record("\(decoded)"); return }
        #expect(params.params?["expression"]?.stringValue?.count == fits.count)
        #expect(throws: (any Error).self) {
            try PercolatorJSON.decoder().decode(Envelope.self, from: request(#"{"tabID":"h:b","method":"Runtime.evaluate","params":{"expression":"\#(over)"}}"#))
        }
        #expect(BrowserCdpParams(tabID: Self.tab, method: "Runtime.evaluate", params: .object(["expression": .string(over)])).validationProblem() != nil)
    }

    @Test func nullParamsAreNoParams() throws {
        let decoded = try PercolatorJSON.decoder().decode(Envelope.self, from: request(#"{"tabID":"h:b","method":"Page.getLayoutMetrics","params":null}"#))
        guard case .request(_, .browserCdp(let params)) = decoded else { Issue.record("\(decoded)"); return }
        #expect(params.params == nil)
    }

    @Test func aMethodIsDomainDotCommandOfAtMost128Bytes() {
        for method in ["Runtime.evaluate", "Input.dispatchKeyEvent", "Page.captureScreenshot", "A.b1"] {
            #expect(BrowserCdpParams(tabID: Self.tab, method: method).validationProblem() == nil, "\(method)")
        }
        let long = "A." + String(repeating: "b", count: BrowserCdpParams.maxMethodBytes - 1)
        #expect(BrowserCdpParams(tabID: Self.tab, method: long).validationProblem() != nil)
        #expect(BrowserCdpParams(tabID: Self.tab, method: "Runtime.").validationProblem() != nil)
    }
}
