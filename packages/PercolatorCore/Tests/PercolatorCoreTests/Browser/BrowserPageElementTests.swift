import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The host's `element` / `capture` twins (#1643). Arg maps and the good answer = host `page_element_tests.cc` rows.
@Suite(.timeLimit(.minutes(1))) struct BrowserPageElementTests {
    static let good: [String: String] = [
        "url": "https://example.com/a", "vw": "800", "vh": "600", "sx": "0", "sy": "120.5", "found": "1",
        "selector": ##"["#save"]"##, "tag": "button", "role": "button", "label": "Save", "text": "Save it",
        "html": #"<button id="save">Save it</button>"#, "x": "0.1", "y": "-0.2", "w": "0.25", "h": "0.05",
        "shown": "1", "frame": "0", "field": "", "styles": #"["display: flex","color: rgb(1, 2, 3)"]"#,
    ]

    @Test func argsPerLookup() {
        #expect(BrowserElementLookup.point(x: 0.5, y: 0, hover: false).hostArgs() == ["x": "0.5", "y": "0"])
        #expect(BrowserElementLookup.point(x: 1, y: 0.25, hover: true).hostArgs() == ["x": "1", "y": "0.25", "hover": "true"])
        #expect(BrowserElementLookup.selector(["#app", "button:nth-of-type(2)"]).hostArgs()
            == ["selector": ##"["#app","button:nth-of-type(2)"]"##])
        #expect(BrowserElementLookup.parent(of: ["#a"]).hostArgs() == ["selector": ##"["#a"]"##, "move": "parent"])
        #expect(BrowserElementLookup.child(of: ["#a"], under: nil).hostArgs() == ["selector": ##"["#a"]"##, "move": "child"])
        #expect(BrowserElementLookup.child(of: ["#a"], under: .init(x: 0.5, y: 0.5)).hostArgs()
            == ["selector": ##"["#a"]"##, "move": "child", "x": "0.5", "y": "0.5"])
    }

    @Test func pointsAreClamped() {
        #expect(BrowserElementLookup.point(x: -3, y: 7, hover: false).hostArgs() == ["x": "0", "y": "1"])
        #expect(BrowserElementLookup.point(x: .nan, y: .infinity, hover: false).hostArgs() == ["x": "0", "y": "0"])
    }

    @Test func requests() {
        let element = BrowserHostRequest.element(tab: "b", .selector(["#a"]))
        #expect(element.op == "element" && element.tab == "b" && element.args == ["selector": ##"["#a"]"##])
        let capture = BrowserHostRequest.capture(tab: "b")
        #expect(capture.op == "capture" && capture.tab == "b" && capture.args.isEmpty)
    }

    @Test func readsAnAnswer() throws {
        let page = try #require(BrowserPageLookup(hostResult: Self.good))
        #expect(page.url == "https://example.com/a" && page.width == 800 && page.height == 600 && page.scrollX == 0 && page.scrollY == 120.5)
        let element = try #require(page.element)
        #expect(element.selector == ["#save"] && element.tag == "button" && element.role == "button" && element.label == "Save")
        #expect(element.text == "Save it" && element.html == #"<button id="save">Save it</button>"#)
        #expect(element.x == 0.1 && element.y == -0.2 && element.width == 0.25 && element.height == 0.05)
        #expect(element.isShown && !element.isForeignFrame && element.field == nil)
        #expect(element.styles == ["display: flex", "color: rgb(1, 2, 3)"])
    }

    @Test func nothingFoundKeepsThePage() throws {
        let page = try #require(BrowserPageLookup(hostResult: Self.good.merging(["found": "0"]) { $1 }))
        #expect(page.element == nil && page.width == 800)
    }

    @Test(arguments: ["vw", "vh", "sx", "sy", "x", "y", "w", "h", "found"])
    func refusesABadNumber(key: String) {
        for value in ["", "x", "nan", "inf", "1e400", "99999999999"] {
            #expect(BrowserPageLookup(hostResult: Self.good.merging([key: value]) { $1 }) == nil, "\(key)=\(value)")
        }
        #expect(BrowserPageLookup(hostResult: Self.good.filter { $0.key != key }) == nil)
        if ["vw", "vh", "w", "h"].contains(key) {
            #expect(BrowserPageLookup(hostResult: Self.good.merging([key: "-1"]) { $1 }) == nil)
        }
    }

    /// The host caps first; an answer past a cap is cut again at a character.
    @Test func capsAgain() throws {
        let long = String(repeating: "€", count: 3000)
        var answer = Self.good
        for key in ["tag", "role", "label", "text", "html"] { answer[key] = long }
        answer["styles"] = "[" + Array(repeating: "\"\(long)\"", count: 40).joined(separator: ",") + "]"
        answer["selector"] = "[\"\(String(repeating: "a", count: BrowserPageElement.maxSelector + 1))\"]"
        answer["url"] = "https://example.com/" + String(repeating: "a", count: BrowserPageElement.maxURL)
        let page = try #require(BrowserPageLookup(hostResult: answer))
        let element = try #require(page.element)
        #expect(page.url.isEmpty && element.selector.isEmpty)
        #expect(element.tag.utf8.count == BrowserPageElement.maxTag / 3 * 3 && element.role.utf8.count == BrowserPageElement.maxRole / 3 * 3)
        #expect(element.label.utf8.count == BrowserPageElement.maxLabel / 3 * 3 && element.text.utf8.count == BrowserPageElement.maxText / 3 * 3)
        #expect(element.html.utf8.count == BrowserPageElement.maxHTML / 3 * 3)
        #expect(element.styles.count == BrowserPageElement.maxStyles && element.styles[0].utf8.count == BrowserPageElement.maxStyle / 3 * 3)
        for bad in ["#a", "[1]", #"[""]"#, ""] {
            #expect(BrowserPageLookup(hostResult: Self.good.merging(["selector": bad]) { $1 })?.element?.selector == [])
        }
    }

    @Test func fields() throws {
        func element(_ field: String) throws -> BrowserPageElement {
            try #require(BrowserPageLookup(hostResult: Self.good.merging(["field": field]) { $1 })?.element)
        }
        #expect(try element("filled").field == .filled && element("filled").text.isEmpty && !element("filled").html.isEmpty)
        #expect(try element("empty").field == .empty)
        for state in ["password", "something new"] {
            let password = try element(state)
            #expect(password.field == .password && password.text.isEmpty && password.html.isEmpty && password.styles.isEmpty)
            #expect(password.label == "Save" && password.selector == ["#save"])
        }
    }

    @Test func readsACapture() {
        let png = BrowserPageCapture(hostResult: ["type": "image/png", "data": "AQID"])
        #expect(png?.type == "image/png" && png?.data == Data([1, 2, 3]))
        #expect(BrowserPageCapture(hostResult: ["type": "image/jpeg", "data": "AQID"])?.type == "image/jpeg")
        for bad in [[:], ["type": "image/png"], ["type": "image/png", "data": ""], ["type": "image/png", "data": "?"],
                    ["type": "text/html", "data": "AQID"]] {
            #expect(BrowserPageCapture(hostResult: bad) == nil)
        }
    }

    /// The caps are the host's (`page_element.h`).
    @Test func hostCapsMatch() throws {
        let header = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("helpers/browser-host/src/page_element.h")
        let text = try String(contentsOf: header, encoding: .utf8)
        for (name, value) in [("Url", BrowserPageElement.maxURL), ("Hops", BrowserPageElement.maxHops), ("Selector", BrowserPageElement.maxSelector),
                              ("Tag", BrowserPageElement.maxTag), ("Role", BrowserPageElement.maxRole), ("Label", BrowserPageElement.maxLabel),
                              ("Text", BrowserPageElement.maxText), ("Html", BrowserPageElement.maxHTML), ("Styles", BrowserPageElement.maxStyles),
                              ("Style", BrowserPageElement.maxStyle)] {
            #expect(text.contains("kMaxElement\(name) = \(value);"), "kMaxElement\(name)")
        }
    }
}
