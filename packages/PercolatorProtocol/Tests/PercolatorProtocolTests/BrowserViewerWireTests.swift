import Foundation
import Testing
@testable import PercolatorProtocol

/// Geometry origin fields and the `browser.viewer` event (#323, protocol 71).
@Suite(.timeLimit(.minutes(1))) struct BrowserViewerWireTests {
    static let host = HostID(rawValue: "h")
    static let tab = BrowserTabID(host: host, local: "b")
    static let session = SessionID(host: host, local: "s")

    private func text(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    @Test func geometryWithAnOriginEncodesIt() throws {
        let params = BrowserGeometryParams(tabID: Self.tab, w: 800, h: 600, scale: 2, x: 120.5, y: -40, below: 77)
        #expect(try text(params) == #"{"below":77,"h":600,"scale":2,"tabID":"h:b","w":800,"x":120.5,"y":-40}"#)
        #expect(try decode(BrowserGeometryParams.self, try text(params)) == params)
    }

    /// What a 69 peer sent (and a viewer without a window sends): no origin, no window.
    @Test func geometryWithoutAnOriginDecodesAsBefore() throws {
        let params = try decode(BrowserGeometryParams.self, #"{"tabID":"h:b","w":8,"h":6}"#)
        #expect(params == BrowserGeometryParams(tabID: Self.tab, w: 8, h: 6))
        #expect(params.x == nil && params.y == nil && params.below == nil)
        #expect(try text(params) == #"{"h":6,"tabID":"h:b","w":8}"#)
    }

    @Test func viewerEventsHaveOnePayloadNamedByTheirKind() throws {
        let cursor = BrowserViewerEvent(sessionID: Self.session, tabID: Self.tab, kind: .cursor(2))
        #expect(try text(cursor) == #"{"cursor":2,"kind":"cursor","sessionID":"h:s","tabID":"h:b"}"#)
        let caret = BrowserViewerEvent(sessionID: Self.session, tabID: Self.tab, kind: .caret(BrowserCaret(
            x: 10, y: 20.5, w: 1, h: 18, sel: BrowserTextRange(location: 3, length: 0), marked: nil)))
        #expect(try text(caret)
            == #"{"caret":{"h":18,"sel":{"length":0,"location":3},"w":1,"x":10,"y":20.5},"kind":"caret","sessionID":"h:s","tabID":"h:b"}"#)
        let key = BrowserViewerEvent(sessionID: Self.session, tabID: Self.tab, kind: .keyUnhandled(BrowserHostKeyUnhandled(code: 12, chars: "q", mods: 8)))
        #expect(try text(key) == #"{"keyUnhandled":{"chars":"q","code":12,"mods":8},"kind":"keyUnhandled","sessionID":"h:s","tabID":"h:b"}"#)
        for event in [cursor, caret, key] {
            #expect(try decode(BrowserViewerEvent.self, try text(event)) == event)
            let envelope = Envelope.event(SequencedEvent(seq: 3, event: .browserViewer(event)))
            #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope)) == envelope)
        }
    }

    @Test func malformedViewerEventsFailToDecode() {
        let bad = [
            #"{"kind":"cursor","sessionID":"h:s","tabID":"h:b"}"#,
            #"{"kind":"wiggle","sessionID":"h:s","tabID":"h:b","cursor":1}"#,
            #"{"kind":"cursor","sessionID":"h:s","tabID":"h:b","cursor":"2"}"#,
            #"{"kind":"caret","sessionID":"h:s","tabID":"h:b","caret":{"x":1}}"#,
            #"{"kind":"keyUnhandled","sessionID":"h:s","tabID":"h:b","keyUnhandled":{"code":70000,"chars":"","mods":0}}"#,
            #"{"cursor":2,"sessionID":"h:s","tabID":"h:b"}"#,
        ]
        for text in bad {
            #expect(throws: (any Error).self, "\(text)") { try decode(BrowserViewerEvent.self, text) }
        }
    }
}
