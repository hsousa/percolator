import Foundation
import Testing

@testable import PercolatorCore
import PercolatorProtocol

@Suite("BrowserHostProtocol", .timeLimit(.minutes(1)))
struct BrowserHostProtocolTests {
    private func line(_ s: String) -> Data { Data(s.utf8) }

    @Test func requestRoundTripEndsWithNewline() throws {
        var request = BrowserHostRequest(op: BrowserHostOp.nav, tab: "t1", args: ["url": "https://x", "origin": "agent"])
        #expect(request.id == 0)
        request.id = 1
        let data = try BrowserHostCodec.encode(request)
        #expect(data.last == UInt8(ascii: "\n"))
        let body = data.dropLast()
        #expect(!body.contains(UInt8(ascii: "\n")))
        let back = try JSONDecoder().decode(BrowserHostRequest.self, from: Data(body))
        #expect(back == request)
    }

    /// The same line as `units_tests.cc` `TestNativeAnswerLines` (host parses it to a dismiss answer): keep in sync.
    @Test func dismissAnswerLineMatchesTheHost() throws {
        let golden = #"{"id":5,"op":"answer","tab":"t1","args":{"id":"7","dismiss":"true"}}"#
        var request = BrowserHostRequest.answer(tab: "t1", id: 7, .dismiss)
        request.id = 5
        #expect(try JSONDecoder().decode(BrowserHostRequest.self, from: line(golden)) == request)
        let sent = try BrowserHostCodec.encode(request)
        #expect(try JSONDecoder().decode(BrowserHostRequest.self, from: Data(sent.dropLast())) == request)
    }

    @Test func requestWithNilTabOmitsKey() throws {
        let data = try BrowserHostCodec.encode(BrowserHostRequest(op: BrowserHostOp.hello, tab: nil, args: [:]))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["tab"] == nil)
        #expect(object["op"] as? String == "hello")
    }

    @Test func replyOkDecodes() {
        let message = BrowserHostCodec.decode(line(#"{"id":1,"ok":true,"result":{}}"#))
        #expect(message == .reply(BrowserHostReply(id: 1, ok: true, code: nil, message: nil, result: [:])))
    }

    @Test func replyErrorDecodes() {
        let message = BrowserHostCodec.decode(line(#"{"id":2,"ok":false,"code":"blocked","message":"nope"}"#))
        #expect(message == .reply(BrowserHostReply(id: 2, ok: false, code: "blocked", message: "nope", result: nil)))
    }

    @Test func eventDecodes() {
        let message = BrowserHostCodec.decode(line(#"{"event":"ready","data":{"version":"156.0.14","build":"abc"}}"#))
        #expect(message == .event(BrowserHostEvent(event: BrowserHostEventName.ready, tab: nil, data: ["version": "156.0.14", "build": "abc"])))
    }

    @Test func eventWithoutDataDecodesEmpty() {
        let message = BrowserHostCodec.decode(line(#"{"event":"ready"}"#))
        #expect(message == .event(BrowserHostEvent(event: BrowserHostEventName.ready, tab: nil, data: [:])))
    }

    @Test func eventWithTabDecodes() {
        let message = BrowserHostCodec.decode(line(#"{"event":"title","tab":"t1","data":{"title":"Hi"}}"#))
        #expect(message == .event(BrowserHostEvent(event: "title", tab: "t1", data: ["title": "Hi"])))
    }

    @Test func unknownFieldsIgnored() {
        let reply = BrowserHostCodec.decode(line(#"{"id":3,"ok":true,"extra":[1,2],"x":{"y":1}}"#))
        #expect(reply == .reply(BrowserHostReply(id: 3, ok: true, code: nil, message: nil, result: nil)))
        let event = BrowserHostCodec.decode(line(#"{"event":"url","data":{"url":"u"},"future":true}"#))
        #expect(event == .event(BrowserHostEvent(event: "url", tab: nil, data: ["url": "u"])))
    }

    @Test func replyVersusEventDiscrimination() {
        guard case .event = BrowserHostCodec.decode(line(#"{"event":"loading","data":{}}"#)) else {
            Issue.record("expected event")
            return
        }
        guard case .reply = BrowserHostCodec.decode(line(#"{"id":1,"ok":true}"#)) else {
            Issue.record("expected reply")
            return
        }
    }

    @Test func undecodableLinesAreNil() {
        #expect(BrowserHostCodec.decode(Data()) == nil)
        #expect(BrowserHostCodec.decode(line("garbage")) == nil)
        #expect(BrowserHostCodec.decode(line(#"{"id":1,"ok":tr"#)) == nil)
        #expect(BrowserHostCodec.decode(line("{}")) == nil)
    }

    @Test func nonObjectJSONIsNil() {
        #expect(BrowserHostCodec.decode(line("[1]")) == nil)
        #expect(BrowserHostCodec.decode(line(#""x""#)) == nil)
        #expect(BrowserHostCodec.decode(line("42")) == nil)
        #expect(BrowserHostCodec.decode(line("null")) == nil)
    }

    /// Lines exactly as the C++ host's `FormatReply`/`FormatEvent` write them (helpers/browser-host/tests/protocol_tests.cc).
    @Test func hostFormattedLinesDecode() {
        #expect(BrowserHostCodec.decode(line(#"{"id":4,"ok":false,"code":"blocked","message":"local-network"}"#))
            == .reply(BrowserHostReply(id: 4, ok: false, code: "blocked", message: "local-network")))
        #expect(BrowserHostCodec.decode(line(#"{"id":5,"ok":true}"#)) == .reply(BrowserHostReply(id: 5, ok: true)))
        #expect(BrowserHostCodec.decode(line(#"{"id":3,"ok":true,"result":{"url":"https://example.com"}}"#))
            == .reply(BrowserHostReply(id: 3, ok: true, result: ["url": "https://example.com"])))
        let escaped = #"{"event":"a\"b","tab":"t\n","data":{"c":"\n\r\t\b\f","q":"a\"b\\c/d","u":"\u0001\u001f\u007f\u0000\u2028\u2029","x":"é😀"}}"#
        #expect(BrowserHostCodec.decode(line(escaped)) == .event(BrowserHostEvent(
            event: "a\"b", tab: "t\n",
            data: ["c": "\n\r\t\u{8}\u{C}", "q": "a\"b\\c/d", "u": "\u{1}\u{1F}\u{7F}\u{0}\u{2028}\u{2029}", "x": "é😀"]
        )))
        // #415: an inspector surface's event, addressed to the surface id.
        #expect(BrowserHostCodec.decode(line(#"{"event":"inspector.closed","tab":"t1#inspector","data":{"reason":"crashed"}}"#))
            == .event(BrowserHostEvent(event: BrowserHostEventName.inspectorClosed, tab: "t1#inspector", data: ["reason": "crashed"])))
        // Invalid UTF-8 is replaced by U+FFFD on the host side, so the line stays decodable.
        #expect(BrowserHostCodec.decode(line("{\"event\":\"e\",\"data\":{\"b\":\"a\u{FFFD}b\"}}"))
            == .event(BrowserHostEvent(event: "e", data: ["b": "a\u{FFFD}b"])))
    }

    /// Byte-identical to `units_tests.cc` `TestNativeEvents` (keep in sync): list payloads are JSON text in one value.
    @Test func hostFormattedNativeEventDecodes() {
        let raw = #"{"event":"menu","tab":"t1","data":{"id":"7","items":"[{\"cmd\":100,\"title\":\"Back\",\"enabled\":true,\"checked\":false,\"sep\":false}]","kind":"context","x":"10","y":"20"}}"#
        guard case .event(let event)? = BrowserHostCodec.decode(line(raw)) else {
            Issue.record("not an event")
            return
        }
        #expect(event.event == BrowserHostEventName.menu && event.tab == "t1")
        #expect(event.data["items"] == #"[{"cmd":100,"title":"Back","enabled":true,"checked":false,"sep":false}]"#)
        #expect(event.data["kind"] == "context" && event.data["id"] == "7" && event.data["x"] == "10" && event.data["y"] == "20")
    }

    @Test func maxLineIs32MiB() {
        #expect(BrowserHostCodec.maxLine == 33_554_432)
    }

    @Test func opAndEventNames() {
        #expect(BrowserHostOp.tabCreate == "tab.create")
        #expect(BrowserHostOp.cdp == "cdp")
        #expect(BrowserHostEventName.downloadCancelled == "download.cancelled")
        #expect(BrowserHostEventName.tabCrashed == "tab.crashed")
        #expect(BrowserHostEventName.navBlocked == "nav.blocked")
        #expect(BrowserHostEventName.keyUnhandled == "key.unhandled")
        #expect(BrowserHostEventName.eventsDropped == "events.dropped")
        #expect(BrowserHostOp.viewer == "viewer" && BrowserHostOp.answer == "answer")
        #expect(BrowserHostEventName.menu == "menu" && BrowserHostEventName.file == "file")
        #expect(BrowserHostEventName.permission == "permission" && BrowserHostEventName.nativeCancelled == "native.cancelled")
        #expect(BrowserHostRequest.viewer(tab: "t1", attached: true) == BrowserHostRequest(op: "viewer", tab: "t1", args: ["attached": "true"]))
        #expect(BrowserHostRequest.viewer(tab: "t1", attached: false).args == ["attached": "false"])
        #expect(BrowserHostOp.inspectorOpen == "inspector.open" && BrowserHostOp.inspectorClose == "inspector.close")
        #expect(BrowserHostEventName.inspectorClosed == "inspector.closed")
        #expect(BrowserHostInspectorClosedReason.allCases.map(\.rawValue) == ["crashed", "inspectorCrashed", "disconnected", "closed"])
    }

    /// Same rows as `inspector_tests.cc` `TestSecrets` (surface ids): keep in sync.
    @Test func inspectorSurfaceIdsMatchTheHost() {
        #expect(BrowserHostSurface.inspector(of: "t1") == "t1#inspector")
        #expect(BrowserHostSurface.inspectorOwner("t1#inspector") == "t1")
        for no in ["t1", "#inspector", "t1#inspectorx", "t1#Inspector", "", "a#b#inspector"] {
            #expect(BrowserHostSurface.inspectorOwner(no) == nil, "\(no)")
        }
        #expect(BrowserHostSurface.isValidTabID("t-1.x_y") && !BrowserHostSurface.isValidTabID(""))
        #expect(!BrowserHostSurface.isValidTabID("a#b") && !BrowserHostSurface.isValidTabID("t1#inspector"))
    }
}
