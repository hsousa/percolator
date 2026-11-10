import Foundation
import Testing
@testable import PercolatorProtocol

/// v83 (#416): `browser.inspector.open|close`, `BrowserTab.inspector`, `surface` on the surface-addressed requests and
/// on `browser.viewer`.
@Suite(.timeLimit(.minutes(1))) struct BrowserInspectorWireTests {
    static let tab = BrowserTabID(host: HostID(rawValue: "h"), local: "b")
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    @Test func theRequestsHaveTheirMethodsAndGoldens() throws {
        let open = Request.browserInspectorOpen(BrowserTabTarget(tabID: Self.tab))
        let close = Request.browserInspectorClose(BrowserTabTarget(tabID: Self.tab))
        #expect(open.method == "browser.inspector.open")
        #expect(close.method == "browser.inspector.close")
        #expect(try json(Envelope.request(id: 3, open)) == #"{"id":3,"method":"browser.inspector.open","params":{"tabID":"h:b"},"type":"req"}"#)
        for request in [open, close] {
            let envelope = Envelope.request(id: 3, request)
            #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope)) == envelope)
        }
    }

    @Test func aTabCarriesItsInspectorAndAnOlderTabHasNone() throws {
        let tab = BrowserTab(id: Self.tab, url: "u", inspector: BrowserInspector(contextID: 7))
        #expect(try json(tab) == #"{"id":"h:b","inspector":{"contextID":7},"url":"u"}"#)
        #expect(try decode(BrowserTab.self, try json(tab)) == tab)
        #expect(try json(BrowserTab(id: Self.tab, url: "u", inspector: BrowserInspector())) == #"{"id":"h:b","inspector":{},"url":"u"}"#)
        #expect(try decode(BrowserTab.self, #"{"id":"h:b","url":"u"}"#).inspector == nil)
        #expect(!(try json(BrowserTab(id: Self.tab, url: "u"))).contains("inspector"))
    }

    @Test func aMalformedInspectorReadsAsNilOrWithoutItsContext() throws {
        for raw in ["3", "true", #""x""#, "[]", "null"] {
            let tab = try decode(BrowserTab.self, #"{"id":"h:b","url":"u","title":"t","inspector":\#(raw)}"#)
            #expect(tab.inspector == nil, "\(raw)")
            #expect(tab.title == "t")
        }
        #expect(try decode(BrowserTab.self, #"{"id":"h:b","url":"u","inspector":{"contextID":-1}}"#).inspector == BrowserInspector())
        #expect(try decode(BrowserTab.self, #"{"id":"h:b","url":"u","inspector":{"contextID":"x","future":1}}"#).inspector == BrowserInspector())
    }

    @Test func surfaceIsOmittedWhenNilSoOlderPayloadsStayByteIdentical() throws {
        #expect(try json(BrowserGeometryParams(tabID: Self.tab, w: 1, h: 2)) == #"{"h":2,"tabID":"h:b","w":1}"#)
        #expect(try json(BrowserInputParams(tabID: Self.tab, args: ["a": "b"])) == #"{"args":{"a":"b"},"tabID":"h:b"}"#)
        #expect(try json(BrowserViewerAttachParams(tabID: Self.tab, attached: true)) == #"{"attached":true,"tabID":"h:b"}"#)
        #expect(try json(BrowserMediaAttachParams(tabID: Self.tab, maxPixels: 4096, maxFps: 30, codecs: [.h264]))
            == #"{"codecs":[2],"maxFps":30,"maxPixels":4096,"tabID":"h:b"}"#)
        #expect(try json(BrowserViewerEvent(sessionID: Self.session, tabID: Self.tab, kind: .cursor(2)))
            == #"{"cursor":2,"kind":"cursor","sessionID":"h:s","tabID":"h:b"}"#)
    }

    @Test func surfaceRoundTripsOnEveryCarrier() throws {
        let geometry = BrowserGeometryParams(tabID: Self.tab, w: 1, h: 2, surface: .inspector)
        #expect(try json(geometry) == #"{"h":2,"surface":"inspector","tabID":"h:b","w":1}"#)
        #expect(try decode(BrowserGeometryParams.self, try json(geometry)) == geometry)
        let input = BrowserInputParams(tabID: Self.tab, args: ["a": "b"], surface: .inspector)
        #expect(try decode(BrowserInputParams.self, try json(input)) == input)
        let viewer = BrowserViewerAttachParams(tabID: Self.tab, attached: false, surface: .page)
        #expect(try json(viewer) == #"{"attached":false,"surface":"page","tabID":"h:b"}"#)
        #expect(try decode(BrowserViewerAttachParams.self, try json(viewer)) == viewer)
        let media = BrowserMediaAttachParams(tabID: Self.tab, maxPixels: 4096, maxFps: 30, codecs: [.h264], surface: .inspector)
        #expect(try json(media) == #"{"codecs":[2],"maxFps":30,"maxPixels":4096,"surface":"inspector","tabID":"h:b"}"#)
        #expect(try decode(BrowserMediaAttachParams.self, try json(media)) == media)
        let event = BrowserViewerEvent(sessionID: Self.session, tabID: Self.tab, kind: .cursor(2), surface: .inspector)
        #expect(try json(event) == #"{"cursor":2,"kind":"cursor","sessionID":"h:s","surface":"inspector","tabID":"h:b"}"#)
        #expect(try decode(BrowserViewerEvent.self, try json(event)) == event)
    }

    /// A request naming a surface this daemon doesn't know fails: it must never land on the page instead.
    @Test func anUnknownSurfaceFailsARequestButNotAnEvent() throws {
        #expect(throws: DecodingError.self) { try decode(BrowserGeometryParams.self, #"{"h":2,"surface":"console","tabID":"h:b","w":1}"#) }
        #expect(throws: DecodingError.self) { try decode(BrowserInputParams.self, #"{"args":{},"surface":"console","tabID":"h:b"}"#) }
        #expect(throws: DecodingError.self) { try decode(BrowserViewerAttachParams.self, #"{"attached":true,"surface":7,"tabID":"h:b"}"#) }
        #expect(throws: DecodingError.self) {
            try decode(BrowserMediaAttachParams.self, #"{"codecs":[2],"maxFps":30,"maxPixels":4096,"surface":"console","tabID":"h:b"}"#)
        }
        let event = try decode(BrowserViewerEvent.self, #"{"cursor":2,"kind":"cursor","sessionID":"h:s","surface":"console","tabID":"h:b"}"#)
        #expect(event.kind == .cursor(2) && event.surface == nil)
        #expect(BrowserSurface.allCases.map(\.rawValue) == ["page", "inspector"])
    }

    @Test func olderPayloadsDecodeWithoutASurface() throws {
        #expect(try decode(BrowserGeometryParams.self, #"{"h":2,"tabID":"h:b","w":1}"#).surface == nil)
        #expect(try decode(BrowserInputParams.self, #"{"tabID":"h:b"}"#).surface == nil)
        #expect(try decode(BrowserViewerAttachParams.self, #"{"attached":true,"tabID":"h:b"}"#).surface == nil)
        #expect(try decode(BrowserMediaAttachParams.self, #"{"codecs":[2],"maxFps":30,"maxPixels":4096,"tabID":"h:b"}"#).surface == nil)
        #expect(try decode(BrowserViewerEvent.self, #"{"cursor":2,"kind":"cursor","sessionID":"h:s","tabID":"h:b"}"#).surface == nil)
    }
}
