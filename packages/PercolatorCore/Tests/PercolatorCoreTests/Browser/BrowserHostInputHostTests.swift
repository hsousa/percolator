import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorCore

/// The host-side halves of `BrowserHostInput` (#323 moved the type to Protocol): the request builder, `key.unhandled`
/// parsing and the wire error's size.
@Suite(.timeLimit(.minutes(1))) struct BrowserHostInputHostTests {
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
        let allMods = BrowserHostEvent(event: "key.unhandled", data: ["code": "6", "chars": "z", "mods": "31"])
        #expect(BrowserHostKeyUnhandled(event: allMods)?.mods == Input.modsMask)
        for over in ["32", "256", "1048576"] {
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
        #expect(BrowserViewerKind(hostEvent: event("swipe", ["dir": "back", "progress": "0.42"]))
            == .swipe(BrowserSwipe(direction: .back, progress: 0.42)))
        #expect(BrowserViewerKind(hostEvent: event("swipe", ["dir": "", "progress": "0"])) == .swipe(.over))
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
            event("swipe", ["dir": "back"]),
            event("swipe", ["progress": "0.5"]),
            event("swipe", ["dir": "up", "progress": "0.5"]),
            event("swipe", ["dir": "back", "progress": "1.5"]),
            event("swipe", ["dir": "back", "progress": "nan"]),
            event("title", ["type": "2"]),
        ]
        for e in bad { #expect(BrowserViewerKind(hostEvent: e) == nil, "\(e)") }
    }

    // MARK: Native UI (#344)

    private static let item = #"{"cmd":1,"title":"A","enabled":true,"checked":false,"sep":false}"#

    @Test func nativeHostEventsParse() {
        let items = "[\(Self.item)]"
        #expect(BrowserViewerKind(hostEvent: event("menu", ["kind": "context", "id": "7", "x": "10", "y": "20", "items": items]))
            == .menu(BrowserMenu(id: 7, kind: .context, x: 10, y: 20, items: [BrowserMenuItem(title: "A")])))
        #expect(BrowserViewerKind(hostEvent: event("menu", ["kind": "select", "id": "8", "x": "20", "y": "21.5", "w": "160", "h": "22",
                                                            "font": "13", "selected": "0", "items": items]))
            == .menu(BrowserMenu(id: 8, kind: .select, x: 20, y: 21.5, w: 160, h: 22, fontSize: 13, selected: 0, items: [BrowserMenuItem(title: "A")])))
        #expect(BrowserViewerKind(hostEvent: event("file", ["id": "9", "mode": "save", "title": "Save", "default": "a.txt", "exts": #"["txt","tar.gz"]"#]))
            == .fileChooser(BrowserFileChooser(id: 9, mode: .save, title: "Save", defaultName: "a.txt", extensions: ["txt", "tar.gz"])))
        #expect(BrowserViewerKind(hostEvent: event("permission", ["id": "10", "origin": "https://a.test", "kinds": #"["camera","microphone"]"#]))
            == .permission(BrowserPermission(id: 10, origin: "https://a.test", kinds: ["camera", "microphone"])))
        #expect(BrowserViewerKind(hostEvent: event("native.cancelled", ["id": "11"])) == .nativeCancelled(11))
        #expect(BrowserViewerKind(hostEvent: event("menu", ["kind": "context", "id": "7", "x": "1", "y": "2", "items": items]))?.nativeID == 7)
        #expect(BrowserViewerKind.cursor(1).nativeID == nil && BrowserViewerKind.nativeID("9223372036854775807") == Int.max)
    }

    /// #1228: a context menu's Copy Link carries the link (`copy`) for the viewer to copy; a `<select>` never does, and an
    /// empty or non-string one is no copy (the menu itself still shows).
    @Test func aContextMenuItemsCopyTextReachesTheViewer() {
        let copy = #"{"cmd":26501,"title":"Copy Link","enabled":true,"checked":false,"sep":false,"copy":"https://a.test/x"}"#
        let items = "[\(copy),\(Self.item)]"
        #expect(BrowserViewerKind(hostEvent: event("menu", ["kind": "context", "id": "7", "x": "1", "y": "2", "items": items]))
            == .menu(BrowserMenu(id: 7, kind: .context, x: 1, y: 2,
                                 items: [BrowserMenuItem(title: "Copy Link", copy: "https://a.test/x"), BrowserMenuItem(title: "A")])))
        let select = event("menu", ["kind": "select", "id": "8", "x": "1", "y": "2", "w": "3", "h": "4", "items": items])
        guard case .menu(let menu)? = BrowserViewerKind(hostEvent: select) else {
            Issue.record("select dropped")
            return
        }
        #expect(menu.items.allSatisfy { $0.copy == nil })
        for odd in [#""copy":"""#, #""copy":7"#] {
            let item = #"{"cmd":26501,"title":"Copy Link","enabled":true,"checked":false,"sep":false,"# + odd + "}"
            let kind = BrowserViewerKind(hostEvent: event("menu", ["kind": "context", "id": "7", "x": "1", "y": "2", "items": "[\(item)]"]))
            #expect(kind == .menu(BrowserMenu(id: 7, kind: .context, x: 1, y: 2, items: [BrowserMenuItem(title: "Copy Link")])), "\(odd)")
        }
    }

    @Test func hostileNativeHostEventsAreDropped() {
        let items = "[\(Self.item)]"
        let menu = ["kind": "context", "id": "7", "x": "1", "y": "2", "items": items]
        var bad: [[String: String]] = []
        let edits = [("id", "0"), ("id", "-1"), ("id", "07"), ("id", "x"), ("id", "99999999999999999999"), ("kind", "dropdown"),
                     ("x", "nan"), ("x", "1e7"), ("y", ""), ("items", "[]"), ("items", "{}"), ("items", "garbage"),
                     ("items", #"[{"cmd":1,"title":"A"}]"#)]
        for (key, value) in edits {
            var data = menu
            data[key] = value
            bad.append(data)
        }
        for key in ["id", "kind", "x", "y", "items"] {
            var data = menu
            data[key] = nil
            bad.append(data)
        }
        var many = menu
        many["items"] = "[" + Array(repeating: Self.item, count: 501).joined(separator: ",") + "]"
        bad.append(many)
        var long = menu
        long["items"] = #"[{"cmd":1,"title":""# + String(repeating: "t", count: 2000) + #"","enabled":true,"checked":false,"sep":false}]"#
        bad.append(long)
        let select = ["kind": "select", "id": "8", "x": "1", "y": "2", "w": "3", "h": "4", "items": items]
        for (key, value) in [("w", "-1"), ("h", "inf"), ("font", "0"), ("font", "500"), ("selected", "1"), ("selected", "-1"), ("selected", "a")] {
            var data = select
            data[key] = value
            bad.append(data)
        }
        var noSize = select
        noSize["w"] = nil
        bad.append(noSize)
        for data in bad { #expect(BrowserViewerKind(hostEvent: event("menu", data)) == nil, "\(data)") }

        let file = ["id": "9", "mode": "open", "exts": "[]"]
        var badFiles: [[String: String]] = []
        for (key, value) in [("mode", "upload"), ("exts", "[1]"), ("exts", #"[".png"]"#), ("exts", #"["PNG"]"#), ("exts", #"["a/b"]"#),
                             ("default", "dir/a.txt"), ("exts", "nope")] {
            var data = file
            data[key] = value
            badFiles.append(data)
        }
        var noExts = file
        noExts["exts"] = nil
        badFiles.append(noExts)
        var tooMany = file
        tooMany["exts"] = "[" + Array(repeating: #""e""#, count: 65).joined(separator: ",") + "]"
        badFiles.append(tooMany)
        for data in badFiles { #expect(BrowserViewerKind(hostEvent: event("file", data)) == nil, "\(data)") }

        let permission = ["id": "10", "origin": "o", "kinds": #"["camera"]"#]
        var badPermissions: [[String: String]] = []
        for (key, value) in [("kinds", "[]"), ("kinds", #"["Camera"]"#), ("kinds", #"["a b"]"#), ("origin", "")] {
            var data = permission
            data[key] = value
            badPermissions.append(data)
        }
        var manyKinds = permission
        manyKinds["kinds"] = "[" + Array(repeating: #""camera""#, count: 33).joined(separator: ",") + "]"
        badPermissions.append(manyKinds)
        var longOrigin = permission
        longOrigin["origin"] = String(repeating: "o", count: (16 << 10) + 1)
        badPermissions.append(longOrigin)
        for data in badPermissions { #expect(BrowserViewerKind(hostEvent: event("permission", data)) == nil, "\(data)") }
        #expect(BrowserViewerKind(hostEvent: event("native.cancelled", ["id": "0"])) == nil)
        #expect(BrowserViewerKind(hostEvent: event("native.cancelled", [:])) == nil)
    }

    @Test func answerRequestBuilder() {
        #expect(BrowserHostRequest.answer(tab: "t", id: 4, .index(-1)) == BrowserHostRequest(op: "answer", tab: "t", args: ["id": "4", "index": "-1"]))
        #expect(BrowserHostRequest.answer(tab: "t", id: 4, .paths(["/a b/é", "/c"])).args == ["id": "4", "paths": #"["/a b/é","/c"]"#])
        #expect(BrowserHostRequest.answer(tab: "t", id: 4, .paths([])).args["paths"] == "[]")
        #expect(BrowserHostRequest.answer(tab: "t", id: 4, .allow(true)).args == ["id": "4", "allow": "true"])
        #expect(BrowserHostRequest.answer(tab: "t", id: 4, .dismiss).args == ["id": "4", "dismiss": "true"])
    }
}
