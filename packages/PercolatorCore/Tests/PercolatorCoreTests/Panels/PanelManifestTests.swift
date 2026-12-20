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
            props: ["repo": .string("a/b"), "limit": .number(20)], words: ["pulls", "reviews"], capabilities: ["open.url"]))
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
        #expect(failure(#"{"panelAPI":1,"capabilities":[],"title":"T","run":"./run","props":[1]}"#) == .invalid("panel.json's props is an object of defaults"))
    }

    @Test func hostileFilesFailWithoutCrashing() {
        #expect(failure("") == .invalid("panel.json isn't a JSON object"))
        #expect(failure("[1]") == .invalid("panel.json isn't a JSON object"))
        #expect(failure("{\"panelAPI\":") == .invalid("panel.json isn't a JSON object"))
        let huge = #"{"panelAPI":1,"capabilities":[],"title":"T","run":"./run","pad":""# + String(repeating: "x", count: PanelManifest.maxBytes) + #""}"#
        #expect(failure(huge) == .invalid("panel.json is larger than 64 KB"))
    }
}
