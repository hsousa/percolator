import Foundation
import Testing
@testable import PercolatorProtocol

/// Native menus, pickers and permission requests through the viewer (#344, protocol 72).
@Suite(.timeLimit(.minutes(1))) struct BrowserNativeWireTests {
    static let host = HostID(rawValue: "h")
    static let tab = BrowserTabID(host: host, local: "b")
    static let session = SessionID(host: host, local: "s")

    private func text(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    @Test func menusEncodeOnlyTheFieldsTheyHave() throws {
        let context = BrowserMenu(id: 7, kind: .context, x: 10, y: 20,
                                  items: [BrowserMenuItem(title: "Back"), BrowserMenuItem(title: "", enabled: false, separator: true)])
        #expect(try text(context) == #"{"id":7,"items":[{"checked":false,"enabled":true,"separator":false,"title":"Back"},{"checked":false,"enabled":false,"separator":true,"title":""}],"kind":"context","x":10,"y":20}"#)
        let select = BrowserMenu(id: 8, kind: .select, x: 20, y: 21.5, w: 160, h: 22, fontSize: 13, selected: 0,
                                 items: [BrowserMenuItem(title: "alpha", checked: true)])
        #expect(try text(select) == #"{"fontSize":13,"h":22,"id":8,"items":[{"checked":true,"enabled":true,"separator":false,"title":"alpha"}],"kind":"select","selected":0,"w":160,"x":20,"y":21.5}"#)
        for menu in [context, select] { #expect(try decode(BrowserMenu.self, try text(menu)) == menu) }
    }

    @Test func viewerEventsCarryTheNativeKinds() throws {
        let cases: [(BrowserViewerKind, String)] = [
            (.menu(BrowserMenu(id: 1, kind: .context, x: 1, y: 2, items: [BrowserMenuItem(title: "A")])),
             #"{"kind":"menu","menu":{"id":1,"items":[{"checked":false,"enabled":true,"separator":false,"title":"A"}],"kind":"context","x":1,"y":2},"sessionID":"h:s","tabID":"h:b"}"#),
            (.fileChooser(BrowserFileChooser(id: 2, mode: .save, title: "Save", defaultName: "a.txt", extensions: ["txt"])),
             #"{"fileChooser":{"defaultName":"a.txt","extensions":["txt"],"id":2,"mode":"save","title":"Save"},"kind":"fileChooser","sessionID":"h:s","tabID":"h:b"}"#),
            (.fileChooser(BrowserFileChooser(id: 5, mode: .multiple)),
             #"{"fileChooser":{"extensions":[],"id":5,"mode":"multiple"},"kind":"fileChooser","sessionID":"h:s","tabID":"h:b"}"#),
            (.permission(BrowserPermission(id: 3, origin: "http://127.0.0.1:8000", kinds: ["camera"])),
             #"{"kind":"permission","permission":{"id":3,"kinds":["camera"],"origin":"http://127.0.0.1:8000"},"sessionID":"h:s","tabID":"h:b"}"#),
            (.nativeCancelled(4), #"{"kind":"nativeCancelled","nativeCancelled":4,"sessionID":"h:s","tabID":"h:b"}"#),
            (.status("https://a.test/x"), #"{"kind":"status","sessionID":"h:s","status":"https://a.test/x","tabID":"h:b"}"#),
            (.swipe(BrowserSwipe(direction: .back, progress: 0.5)),
             #"{"kind":"swipe","sessionID":"h:s","swipe":{"direction":"back","progress":0.5},"tabID":"h:b"}"#),
            (.swipe(.over), #"{"kind":"swipe","sessionID":"h:s","swipe":{"progress":0},"tabID":"h:b"}"#),
        ]
        for (kind, golden) in cases {
            let event = BrowserViewerEvent(sessionID: Self.session, tabID: Self.tab, kind: kind)
            #expect(try text(event) == golden)
            #expect(try decode(BrowserViewerEvent.self, golden) == event)
            let envelope = Envelope.event(SequencedEvent(seq: 3, event: .browserViewer(event)))
            #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope)) == envelope)
        }
        // The #323 kinds are unchanged.
        #expect(try decode(BrowserViewerEvent.self, #"{"cursor":2,"kind":"cursor","sessionID":"h:s","tabID":"h:b"}"#).kind == .cursor(2))
    }

    @Test func malformedNativeViewerEventsFailToDecode() {
        let bad = [
            #"{"kind":"menu","sessionID":"h:s","tabID":"h:b"}"#,
            #"{"kind":"menu","menu":{"id":1,"kind":"dropdown","x":1,"y":2,"items":[]},"sessionID":"h:s","tabID":"h:b"}"#,
            #"{"kind":"menu","menu":{"id":1,"kind":"context","x":1,"y":2},"sessionID":"h:s","tabID":"h:b"}"#,
            #"{"kind":"menu","menu":{"id":"1","kind":"context","x":1,"y":2,"items":[]},"sessionID":"h:s","tabID":"h:b"}"#,
            #"{"kind":"fileChooser","fileChooser":{"id":2,"mode":"upload","extensions":[]},"sessionID":"h:s","tabID":"h:b"}"#,
            #"{"kind":"fileChooser","fileChooser":{"id":2,"mode":"open"},"sessionID":"h:s","tabID":"h:b"}"#,
            #"{"kind":"permission","permission":{"id":3,"origin":"o"},"sessionID":"h:s","tabID":"h:b"}"#,
            #"{"kind":"nativeCancelled","nativeCancelled":"4","sessionID":"h:s","tabID":"h:b"}"#,
            #"{"kind":"nativeCancelled","sessionID":"h:s","tabID":"h:b"}"#,
        ]
        for text in bad {
            #expect(throws: (any Error).self, "\(text)") { try decode(BrowserViewerEvent.self, text) }
        }
    }

    @Test func requestsEncodeAndDecode() throws {
        let attach = BrowserViewerAttachParams(tabID: Self.tab, attached: true)
        #expect(try text(attach) == #"{"attached":true,"tabID":"h:b"}"#)
        let answers: [(BrowserNativeAnswer, String)] = [
            (.index(-1), #"{"answer":{"index":-1},"id":9,"tabID":"h:b"}"#),
            (.paths(["/Users/me/a.png"]), #"{"answer":{"paths":["/Users/me/a.png"]},"id":9,"tabID":"h:b"}"#),
            (.paths([]), #"{"answer":{"paths":[]},"id":9,"tabID":"h:b"}"#),
            (.allow(false), #"{"answer":{"allow":false},"id":9,"tabID":"h:b"}"#),
            (.dismiss, #"{"answer":{"dismiss":true},"id":9,"tabID":"h:b"}"#),
        ]
        for (answer, golden) in answers {
            let params = BrowserNativeAnswerParams(tabID: Self.tab, id: 9, answer: answer)
            #expect(try text(params) == golden)
            #expect(try decode(BrowserNativeAnswerParams.self, golden) == params)
        }
        let requests: [Request] = [.browserViewerAttach(attach), .browserNativeAnswer(BrowserNativeAnswerParams(tabID: Self.tab, id: 9, answer: .allow(true)))]
        #expect(requests.map(\.method) == ["browser.viewer.attach", "browser.native.answer"])
        for request in requests {
            let envelope = Envelope.request(id: 4, request)
            #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope)) == envelope)
        }
    }

    @Test func anAnswerHasExactlyOneShape() {
        let bad = [
            #"{}"#, #"{"index":1,"allow":true}"#, #"{"paths":"/a"}"#, #"{"index":"1"}"#, #"{"allow":1}"#, #"{"index":1.5}"#,
            #"{"dismiss":false}"#, #"{"dismiss":1}"#, #"{"dismiss":"true"}"#, #"{"dismiss":true,"allow":false}"#,
            #"{"dismiss":true,"index":-1}"#,
        ]
        for text in bad {
            #expect(throws: (any Error).self, "\(text)") { try decode(BrowserNativeAnswer.self, text) }
        }
        #expect(throws: (any Error).self) { try decode(BrowserViewerAttachParams.self, #"{"tabID":"h:b"}"#) }
        #expect(throws: (any Error).self) { try decode(BrowserNativeAnswerParams.self, #"{"tabID":"h:b","id":1}"#) }
    }

    @Test func hostilePayloadsFailOrStayBounded() throws {
        // Missing / wrong-typed fields on the new request params and payload structs.
        #expect(throws: (any Error).self) { try decode(BrowserViewerAttachParams.self, #"{"tabID":"h:b","attached":"yes"}"#) }
        #expect(throws: (any Error).self) { try decode(BrowserViewerAttachParams.self, #"{"attached":true}"#) }
        #expect(throws: (any Error).self) { try decode(BrowserNativeAnswerParams.self, #"{"tabID":"h:b","answer":{"index":0}}"#) }
        #expect(throws: (any Error).self) { try decode(BrowserNativeAnswerParams.self, #"{"tabID":"h:b","id":1,"answer":{"index":0,"paths":[]}}"#) }
        #expect(throws: (any Error).self) { try decode(BrowserNativeAnswer.self, #"{"paths":[1]}"#) }
        #expect(throws: (any Error).self) { try decode(BrowserNativeAnswer.self, #"{"paths":null}"#) }
        #expect(throws: (any Error).self) { try decode(BrowserNativeAnswer.self, #"{"bogus":1}"#) }
        #expect(throws: (any Error).self) { try decode(BrowserMenuItem.self, #"{"enabled":true}"#) }
        #expect(throws: (any Error).self) { try decode(BrowserPermission.self, #"{"id":1,"origin":"o","kinds":"camera"}"#) }
        // Large arrays and strings round-trip without loss or crash.
        let paths = (0..<5_000).map { "/p/\($0)" }
        let big = BrowserNativeAnswerParams(tabID: Self.tab, id: 1, answer: .paths(paths))
        #expect(try decode(BrowserNativeAnswerParams.self, try text(big)) == big)
        let items = (0..<5_000).map { BrowserMenuItem(title: String(repeating: "x", count: 1_000 + $0)) }
        let menu = BrowserMenu(id: 1, kind: .select, x: 0, y: 0, items: items)
        #expect(try decode(BrowserMenu.self, try text(menu)) == menu)
    }

    /// Method names only; local-only / tool denial is Core's (`BrowserRequestRoutingTests.viewerAttachAndAnswersAreForLocalViewersOnly`).
    @Test func nativeRequestMethodNames() {
        let attach = Request.browserViewerAttach(BrowserViewerAttachParams(tabID: Self.tab, attached: true))
        let answer = Request.browserNativeAnswer(BrowserNativeAnswerParams(tabID: Self.tab, id: 1, answer: .allow(true)))
        #expect(attach.method == "browser.viewer.attach")
        #expect(answer.method == "browser.native.answer")
    }
}
