import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `panel.json` (#1417, ADR 0050): what parses, what is defaulted or capped, and what fails with which message.
@Suite(.timeLimit(.minutes(1))) struct PanelManifestTests {
    private func parse(_ text: String) throws(PanelManifestError) -> PanelManifest {
        try PanelManifest.parse(Data(text.utf8))
    }

    private func failure(_ text: String) -> PanelManifestError? {
        do {
            _ = try parse(text)
            return nil
        } catch {
            return error
        }
    }

    @Test func aFullManifestParses() throws {
        let manifest = try parse(#"""
        { "panelAPI": 1, "title": " PR queue ", "symbol": "arrow.triangle.pull", "run": ["./panel.py", "--fast"],
          "refresh": { "every": 60 }, "timeout": 2.5, "props": { "repo": "a/b", "limit": 20 }, "words": ["pulls", "", 3, "reviews"],
          "capabilities": ["open.url"], "future": true }
        """#)
        #expect(manifest == PanelManifest(
            panelAPI: 1, title: "PR queue", symbol: "arrow.triangle.pull", run: ["./panel.py", "--fast"],
            refresh: PanelRefreshSpec(every: .seconds(60)), timeout: .milliseconds(2500),
            props: [PanelProp(name: "limit", defaultValue: .number(20)), PanelProp(name: "repo", defaultValue: .string("a/b"))], words: ["pulls", "reviews"], capabilities: ["open.url"]))
    }

    @Test func theMinimumIsDefaulted() throws {
        let manifest = try parse(#"{"panelAPI":1,"capabilities":[],"title":"T","run":"./run"}"#)
        #expect(manifest.run == ["./run"])
        #expect(manifest.timeout == PanelManifest.defaultTimeout)
        #expect(manifest.symbol == nil && manifest.props == nil && manifest.words == nil && manifest.refresh == .none)
    }

    @Test func aLongTimeoutIsCapped() throws {
        #expect(try parse(#"{"panelAPI":1,"capabilities":[],"title":"T","run":"./run","timeout":100000}"#).timeout == PanelManifest.maxTimeout)
        // Past Int64 milliseconds: capped, never a trap (a repo's panel.json must not crash the daemon).
        #expect(try parse(#"{"panelAPI":1,"capabilities":[],"title":"T","run":"./run","timeout":1e300}"#).timeout == PanelManifest.maxTimeout)
        #expect(failure(#"{"panelAPI":1,"capabilities":[],"title":"T","run":"./run","timeout":0}"#) != nil)
        #expect(failure(#"{"panelAPI":1,"capabilities":[],"title":"T","run":"./run","timeout":"30"}"#) != nil)
    }

    @Test func aNewerAPIAsksForANewerPercolator() {
        let error = failure(#"{"panelAPI":\#(PanelTree.currentAPI + 1),"title":"T","run":"./run"}"#)
        #expect(error == .newerAPI(PanelTree.currentAPI + 1))
        #expect(error?.message == "This panel needs a newer Percolator (panelAPI \(PanelTree.currentAPI + 1))")
    }

    @Test func badRequiredFieldsAreNamed() {
        #expect(failure(#"{"title":"T","run":"./run"}"#) == .invalid("panel.json needs a whole-number panelAPI"))
        #expect(failure(#"{"panelAPI":1.5,"title":"T","run":"./run"}"#) == .invalid("panel.json needs a whole-number panelAPI"))
        #expect(failure(#"{"panelAPI":0,"title":"T","run":"./run"}"#) == .invalid("panel.json needs a whole-number panelAPI"))
        #expect(failure(#"{"panelAPI":1,"capabilities":[],"title":"  ","run":"./run"}"#) == .invalid("panel.json needs a title"))
        #expect(failure(#"{"panelAPI":1,"capabilities":[],"title":"a\u0007b","run":"./run"}"#) == .invalid("panel.json needs a title"))
        let run = PanelManifestError.invalid("panel.json's run is the program and its arguments, as a list of strings")
        for bad in [#""run":[]"#, #""run":["./a",1]"#, #""run":[""]"#, #""run":["./a\u0000b"]"#, #""run":7"#, #""x":1"#] {
            #expect(failure(#"{"panelAPI":1,"capabilities":[],"title":"T",\#(bad)}"#) == run)
        }
        #expect(failure(#"{"panelAPI":1,"capabilities":[],"title":"T","run":"./run","props":[1]}"#) == .invalid("panel.json's props is an object of props by name"))
    }

    // MARK: - Props (#1486, ADR 0055)

    private func props(_ text: String) throws(PanelManifestError) -> [PanelProp]? {
        try parse(#"{"panelAPI":1,"capabilities":[],"title":"T","run":"./run","props":\#(text)}"#).props
    }

    @Test func aPropIsADescriptorOrAPlainDefault() throws {
        let picker = #"{"default":"open","ask":true,"kind":"picker","label":" State ","help":"Which ones","options":[{"value":"open","title":"Open"},{"value":"all","title":"All","symbol":"tray"}]}"#
        let parsed = try props(#"{"state":\#(picker),"note":{"default":"a\nb","kind":"textarea"},"drafts":true,"quiet":{"default":false},"map":{"default":{"a":1}},"none":{"default":null},"list":[1],"future":{"default":1,"new":true}}"#)
        #expect(parsed == [
            PanelProp(name: "drafts", defaultValue: .bool(true), kind: .toggle),
            PanelProp(name: "future", defaultValue: .number(1)),
            PanelProp(name: "list", defaultValue: .array([.number(1)])),
            PanelProp(name: "map", defaultValue: .object(["a": .number(1)])),
            PanelProp(name: "none", defaultValue: .null),
            PanelProp(name: "note", defaultValue: .string("a\nb"), kind: .textarea),
            PanelProp(name: "quiet", defaultValue: .bool(false), kind: .toggle),
            PanelProp(
                name: "state", defaultValue: .string("open"), kind: .picker, ask: true, label: "State", help: "Which ones",
                options: [PanelOption(value: "open", title: "Open"), PanelOption(value: "all", title: "All", symbol: "tray")]),
        ])
        #expect(try props("{}") == nil)
    }

    @Test(arguments: [
        (#"{"a.b":1}"#, "prop names"), (#"{"":1}"#, "prop names"),
        (#"{"x":{}}"#, "props.x needs a default"), (#"{"x":{"repo":"a/b"}}"#, "props.x needs a default"),
        (#"{"x":{"default":"a","kind":"slider"}}"#, "props.x.kind is one of text, textarea, picker, toggle"),
        (#"{"x":{"default":"a","ask":"yes"}}"#, "props.x.ask is true or false"),
        (#"{"x":{"default":"a","label":3}}"#, "props.x.label is a line"), (#"{"x":{"default":"a","help":""}}"#, "props.x.help is a line"),
        (#"{"x":{"default":"a","kind":"toggle"}}"#, "props.x.default doesn't fit its kind, toggle"),
        (#"{"x":{"default":3,"kind":"textarea"}}"#, "props.x.default doesn't fit its kind, textarea"),
        (#"{"x":{"default":"a","kind":"picker"}}"#, "props.x.options is a list"),
        (#"{"x":{"default":"b","kind":"picker","options":[{"value":"a","title":"A"}]}}"#, "props.x.default doesn't fit its kind, picker"),
        (#"{"x":{"default":"a","kind":"picker","options":[{"value":"a","title":"A"},{"value":"a","title":"B"}]}}"#, "props.x.options is a list"),
        (#"{"x":{"default":"a","kind":"picker","options":[{"value":"a","title":"A"},{"value":"b"}]}}"#, "props.x.options is a list"),
        (#"{"x":{"default":"a","options":[{"value":"a","title":"A"}]}}"#, "props.x.options needs kind picker"),
    ])
    func aBadPropFailsTheManifestNamingIt(_ text: String, _ message: String) {
        do {
            _ = try props(text)
            Issue.record("\(text) parsed")
        } catch {
            #expect(error.message.contains(message), "\(error.message)")
        }
    }

    @Test func aRunGetsTheDefaultThenTheSavedValueThenTheTabsOwn() throws {
        let manifest = try parse(#"{"panelAPI":1,"capabilities":[],"title":"T","run":"./run","props":{"a":"1","b":"2","c":"3","n":4}}"#)
        let saved: [String: JSONValue] = ["b": .string("saved"), "c": .string("saved"), "n": .string("not a number"), "gone": .bool(true)]
        #expect(manifest.props(saved: [saved], own: ["c": .string("own"), "extra": .null])
            == ["a": .string("1"), "b": .string("saved"), "c": .string("own"), "n": .number(4), "extra": .null])
    }

    @Test func hostileFilesFailWithoutCrashing() {
        #expect(failure("") == .invalid("panel.json isn't a JSON object"))
        #expect(failure("[1]") == .invalid("panel.json isn't a JSON object"))
        #expect(failure("{\"panelAPI\":") == .invalid("panel.json isn't a JSON object"))
        let huge = #"{"panelAPI":1,"capabilities":[],"title":"T","run":"./run","pad":""# + String(repeating: "x", count: PanelManifest.maxBytes) + #""}"#
        #expect(failure(huge) == .invalid("panel.json is larger than 64 KB"))
    }
}
