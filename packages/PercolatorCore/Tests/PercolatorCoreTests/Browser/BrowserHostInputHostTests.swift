import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorCore

/// The host-side halves of `BrowserHostInput` (#323 moved the type to Protocol): the request builder, `key.unhandled`
/// parsing and the wire error's size.
@Suite struct BrowserHostInputHostTests {
    typealias Input = BrowserHostInput

    @Test func requestBuilder() throws {
        let r = BrowserHostRequest.input(id: 7, tab: "t1", .mouse(try .init(phase: .up, x: 1, y: 2)))
        #expect(r.id == 7 && r.op == "input" && r.tab == "t1")
        #expect(r.args == ["type": "mouse", "phase": "up", "x": "1", "y": "2"])
        #expect(BrowserHostRequest.input(tab: "t1", .focus(true)).args == ["type": "focus", "on": "true"])
    }

    @Test func keyUnhandledDecodes() throws {
        let ok = BrowserHostEvent(event: "key.unhandled", tab: "t", data: ["code": "6", "chars": "z", "mods": "8"])
        #expect(BrowserHostKeyUnhandled(event: ok) == BrowserHostKeyUnhandled(code: 6, chars: "z", mods: 8))
        let empty = BrowserHostEvent(event: "key.unhandled", data: ["code": "0", "chars": "", "mods": "0"])
        #expect(BrowserHostKeyUnhandled(event: empty)?.chars == "")
        for missing in ["code", "chars", "mods"] {
            var data = ["code": "6", "chars": "z", "mods": "8"]
            data[missing] = nil
            #expect(BrowserHostKeyUnhandled(event: BrowserHostEvent(event: "key.unhandled", data: data)) == nil, Comment(rawValue: missing))
        }
        for bad in ["x", "", "-1", "1.5", " 1", "65536", "+1"] {
            let e = BrowserHostEvent(event: "key.unhandled", data: ["code": bad, "chars": "z", "mods": "8"])
            #expect(BrowserHostKeyUnhandled(event: e) == nil, Comment(rawValue: bad))
        }
        let badMods = BrowserHostEvent(event: "key.unhandled", data: ["code": "6", "chars": "z", "mods": "abc"])
        #expect(BrowserHostKeyUnhandled(event: badMods) == nil)
        let allMods = BrowserHostEvent(event: "key.unhandled", data: ["code": "6", "chars": "z", "mods": "15"])
        #expect(BrowserHostKeyUnhandled(event: allMods)?.mods == Input.modsMask)
        for over in ["16", "256", "1048576"] {
            let e = BrowserHostEvent(event: "key.unhandled", data: ["code": "6", "chars": "z", "mods": over])
            #expect(BrowserHostKeyUnhandled(event: e) == nil, Comment(rawValue: over))
        }
        #expect(BrowserHostKeyUnhandled(event: BrowserHostEvent(event: "title", data: ["code": "6", "chars": "z", "mods": "8"])) == nil)
    }

    @Test func anUnknownFieldsWireErrorIsShort() {
        var args = ["type": "key", "phase": "down", "code": "0"]
        args[String(repeating: "x", count: 10_000)] = "v"
        do {
            _ = try BrowserHostInput(args: args)
            Issue.record("accepted")
        } catch {
            let message = (BrowserService.wireError(error) as? ProtocolError)?.message ?? ""
            #expect(message.utf8.count < 100, "\(message)")
        }
    }

    // MARK: viewer events (#323)

    private func event(_ name: String, _ data: [String: String]) -> BrowserHostEvent { BrowserHostEvent(event: name, tab: "t", data: data) }

    @Test func hostViewerEventsParse() {
        #expect(BrowserViewerKind(hostEvent: event("cursor", ["type": "2"])) == .cursor(2))
        #expect(BrowserViewerKind(hostEvent: event("text", ["sel": "3,0", "marked": "-1,0", "rect": "10,20.5,1,18"]))
            == .caret(BrowserCaret(x: 10, y: 20.5, w: 1, h: 18, sel: BrowserTextRange(location: 3, length: 0), marked: nil)))
        #expect(BrowserViewerKind(hostEvent: event("text", ["sel": "-1,0", "marked": "2,3", "rect": "1e+2,-5,0,0"]))
            == .caret(BrowserCaret(x: 100, y: -5, w: 0, h: 0, sel: nil, marked: BrowserTextRange(location: 2, length: 3))))
        #expect(BrowserViewerKind(hostEvent: event("key.unhandled", ["code": "12", "chars": "q", "mods": "8"]))
            == .keyUnhandled(BrowserHostKeyUnhandled(code: 12, chars: "q", mods: 8)))
    }

    @Test func malformedHostViewerEventsAreDropped() {
        let bad: [BrowserHostEvent] = [
            event("cursor", [:]), event("cursor", ["type": "-1"]), event("cursor", ["type": "256"]), event("cursor", ["type": "2.5"]),
            event("cursor", ["type": " 2"]),
            event("text", ["sel": "3,0", "marked": "-1,0"]),
            event("text", ["sel": "3,0", "marked": "-1,0", "rect": "1,2,3"]),
            event("text", ["sel": "3,0", "marked": "-1,0", "rect": "1,2,3,nan"]),
            event("text", ["sel": "3,0", "marked": "-1,0", "rect": "1,2,-3,4"]),
            event("text", ["sel": "3,0", "marked": "-1,0", "rect": "2000000,2,3,4"]),
            event("text", ["sel": "3", "marked": "-1,0", "rect": "1,2,3,4"]),
            event("text", ["sel": "3,-1", "marked": "-1,0", "rect": "1,2,3,4"]),
            event("text", ["sel": "-2,0", "marked": "-1,0", "rect": "1,2,3,4"]),
            event("text", ["sel": "x,0", "marked": "-1,0", "rect": "1,2,3,4"]),
            event("text", ["marked": "-1,0", "rect": "1,2,3,4"]),
            event("key.unhandled", ["code": "12", "chars": String(repeating: "q", count: 17), "mods": "8"]),
            event("key.unhandled", ["code": "12", "chars": "q", "mods": "99"]),
            event("title", ["type": "2"]),
        ]
        for e in bad { #expect(BrowserViewerKind(hostEvent: e) == nil, "\(e)") }
    }
}
