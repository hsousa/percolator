import Foundation
import Testing
@testable import PercolatorProtocol

/// Live browser tab state and the tab requests (#319, protocol 69).
@Suite(.timeLimit(.minutes(1))) struct BrowserLiveWireTests {
    static let host = HostID(rawValue: "h")
    static let tab = BrowserTabID(host: host, local: "b")
    static let session = SessionID(host: host, local: "s")
    static let live = BrowserTab(
        id: tab, url: "https://example.com/", title: "Example", loading: true, canGoBack: true, canGoForward: false,
        contextID: 42, viewport: BrowserViewport(w: 800, h: 600, scale: 2), agentActive: true
    )

    private func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    private func json(_ envelope: Envelope) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    @Test func aLiveTabRoundTrips() throws {
        #expect(try roundTrip(Self.live) == Self.live)
    }

    @Test func aTabWithoutLiveFieldsEncodesNoneOfThem() throws {
        let keys = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(BrowserTab(id: Self.tab, url: "")))
        #expect((keys as? [String: Any]).map { $0.keys.sorted() } == ["id", "url"])
    }

    /// What an older daemon (or a sessions.json) sends: no live fields at all.
    @Test func anOlderPayloadDecodesWithNoLiveState() throws {
        let tab = try decode(BrowserTab.self, #"{"id":"h:b","url":"https://a.test/","title":"T"}"#)
        #expect(tab == BrowserTab(id: Self.tab, url: "https://a.test/", title: "T"))
    }

    /// A malformed live field reads as nil; it never fails the tab (or the session's tab list).
    @Test func malformedLiveFieldsReadAsNil() throws {
        let text = #"{"id":"h:b","url":"","loading":"yes","canGoBack":1,"contextID":-3,"viewport":5,"agentActive":"no"}"#
        #expect(try decode(BrowserTab.self, text) == BrowserTab(id: Self.tab, url: ""))
    }

    @Test func moreMalformedLiveFieldsReadAsNil() throws {
        let text = #"{"id":"h:b","url":"u","loading":null,"canGoForward":[],"contextID":4294967296,"viewport":{"w":1},"agentActive":{}}"#
        #expect(try decode(BrowserTab.self, text) == BrowserTab(id: Self.tab, url: "u"))
        let big = try decode(BrowserTab.self, #"{"id":"h:b","url":"u","contextID":4294967295}"#)
        #expect(big.contextID == UInt32.max)
    }

    @Test func aBadLiveFieldDoesNotDropTheSessionsTabs() throws {
        let text = #"{"browserTabs":[{"id":"h:b","url":"u","loading":"x"},{"id":"h:c","url":"v","viewport":"big"}]}"#
        struct Holder: Decodable { var browserTabs: [BrowserTab] }
        let holder = try decode(Holder.self, text)
        #expect(holder.browserTabs.map(\.url) == ["u", "v"])
    }

    @Test func aMissingURLStillFailsTheTab() {
        #expect(throws: DecodingError.self) { try decode(BrowserTab.self, #"{"id":"h:b"}"#) }
        #expect(throws: DecodingError.self) { try decode(BrowserTab.self, #"{"url":"u"}"#) }
        #expect(throws: DecodingError.self) { try decode(BrowserTab.self, #"{"id":"h:b","url":5}"#) }
    }

    @Test func everyTabRequestRoundTrips() throws {
        let target = BrowserTabTarget(tabID: Self.tab)
        let requests: [Request] = [
            .browserNavigate(BrowserNavigateParams(tabID: Self.tab, url: "https://example.com/")),
            .browserBack(target), .browserForward(target), .browserReload(target), .browserControl(target),
            .browserGeometry(BrowserGeometryParams(tabID: Self.tab, w: 800, h: 600, scale: 2)),
            .browserGeometry(BrowserGeometryParams(tabID: Self.tab, w: 800, h: 600, scale: nil)),
            .browserInput(BrowserInputParams(tabID: Self.tab, args: ["type": "mouse", "phase": "down", "x": "1", "y": "2"])),
            .browserZoom(BrowserZoomParams(tabID: Self.tab, level: -1.5)),
        ]
        for request in requests {
            #expect(try roundTrip(Envelope.request(id: 7, request)) == .request(id: 7, request), "\(request.method)")
        }
    }

    /// The four target-only methods share one params type; each must decode to its own case.
    @Test func eachTargetMethodDecodesToItsOwnCase() throws {
        let target = BrowserTabTarget(tabID: Self.tab)
        let cases: [(String, Request)] = [
            ("browser.back", .browserBack(target)), ("browser.forward", .browserForward(target)),
            ("browser.reload", .browserReload(target)), ("browser.control", .browserControl(target)),
        ]
        for (method, request) in cases {
            let text = #"{"id":1,"method":"\#(method)","params":{"tabID":"h:b"},"type":"req"}"#
            #expect(try decode(Envelope.self, text) == .request(id: 1, request), "\(method)")
            #expect(request.method == method)
        }
    }

    @Test func backRequestGolden() throws {
        #expect(try json(.request(id: 1, .browserBack(BrowserTabTarget(tabID: Self.tab))))
            == #"{"id":1,"method":"browser.back","params":{"tabID":"h:b"},"type":"req"}"#)
    }

    @Test func geometryWithoutScaleOmitsIt() throws {
        #expect(try json(.request(id: 1, .browserGeometry(BrowserGeometryParams(tabID: Self.tab, w: 8, h: 6))))
            == #"{"id":1,"method":"browser.geometry","params":{"h":6,"tabID":"h:b","w":8},"type":"req"}"#)
        let params = try decode(BrowserGeometryParams.self, #"{"tabID":"h:b","w":8,"h":6}"#)
        #expect(params.scale == nil)
    }

    @Test func hostileRequestParamsFailToDecode() {
        let bad = [
            #"{"id":1,"method":"browser.navigate","params":{"tabID":"h:b"},"type":"req"}"#,
            #"{"id":1,"method":"browser.navigate","params":{"tabID":"nocolon","url":"u"},"type":"req"}"#,
            #"{"id":1,"method":"browser.back","params":{},"type":"req"}"#,
            #"{"id":1,"method":"browser.back","type":"req"}"#,
            #"{"id":1,"method":"browser.geometry","params":{"tabID":"h:b","w":"8","h":6},"type":"req"}"#,
            #"{"id":1,"method":"browser.geometry","params":{"tabID":"h:b","w":8.5,"h":6},"type":"req"}"#,
            #"{"id":1,"method":"browser.input","params":{"tabID":"h:b","args":{"x":1}},"type":"req"}"#,
            #"{"id":1,"method":"browser.input","params":{"tabID":"h:b","remote":{"kind":"nope"}},"type":"req"}"#,
            #"{"id":1,"method":"browser.zoom","params":{"tabID":"h:b","level":"1"},"type":"req"}"#,
        ]
        for text in bad {
            #expect(throws: DecodingError.self, "\(text)") { try decode(Envelope.self, text) }
        }
    }

    @Test func theViewportResultAndTheTabStateEventRoundTrip() throws {
        let response = Envelope.response(id: 3, .browserViewport(BrowserViewport(w: 800, h: 600, scale: 2)))
        #expect(try roundTrip(response) == response)
        let event = Envelope.event(SequencedEvent(seq: 9, event: .browserTabState(BrowserTabState(sessionID: Self.session, tab: Self.live))))
        #expect(try roundTrip(event) == event)
        #expect(try json(.response(id: 3, .browserViewport(BrowserViewport(w: 800, h: 600, scale: 2))))
            == #"{"id":3,"ok":true,"result":{"kind":"browserViewport","value":{"h":600,"scale":2,"w":800}},"type":"res"}"#)
    }

    @Test func aTabStateEventNeedsItsSessionAndTab() {
        let bad = [
            #"{"event":"browser.tabState","payload":{"sessionID":"h:s"},"seq":1,"type":"evt"}"#,
            #"{"event":"browser.tabState","payload":{"tab":{"id":"h:b","url":""}},"seq":1,"type":"evt"}"#,
        ]
        let good = #"{"event":"browser.tabState","payload":{"sessionID":"h:s","tab":{"id":"h:b","url":""}},"seq":1,"type":"evt"}"#
        #expect((try? decode(Envelope.self, good)) != nil)
        for text in bad {
            #expect(throws: (any Error).self, "\(text)") { try decode(Envelope.self, text) }
        }
    }

    @Test func theNewErrorCodesDecodeAndAnUnknownOneStaysTolerant() throws {
        for code in [ProtocolError.Code.browserUnavailable, .browserTaken] {
            #expect(try roundTrip(ProtocolError(code: code, message: "m")).code == code)
        }
        #expect(try decode(ProtocolError.self, #"{"code":"browserFuture","message":"m"}"#).code == .internalError)
    }
}
