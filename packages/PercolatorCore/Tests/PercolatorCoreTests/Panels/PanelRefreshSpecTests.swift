import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `panel.json`'s `refresh` (#1418, ADR 0050): a number or `{every, hidden, watch, on}`, clamped and checked.
@Suite(.timeLimit(.minutes(1))) struct PanelRefreshSpecTests {
    private func parse(_ json: String) throws(PanelManifestError) -> PanelRefreshSpec {
        let value = try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        return try PanelRefreshSpec.parse(value)
    }

    @Test func absentOrNullIsNone() throws {
        #expect(try PanelRefreshSpec.parse(nil) == .none)
        #expect(try parse("null") == .none)
        #expect(PanelRefreshSpec.none.every == nil && PanelRefreshSpec.none.hidden == .backoff)
    }

    @Test func aNumberIsTheIntervalClampedToTenSecondsAndADay() throws {
        #expect(try parse("300").every == .seconds(300))
        #expect(try parse("2").every == .seconds(10))
        #expect(try parse("1e12").every == .seconds(86_400))
        #expect(try parse("12.5").every == .milliseconds(12_500))
    }

    @Test func theObjectFormReadsEveryField() throws {
        let spec = try parse(#"{"every": 60, "hidden": "always", "watch": ["./docs/", "a//b", "."], "on": ["git", "agent", "later"]}"#)
        #expect(spec == PanelRefreshSpec(every: .seconds(60), hidden: .always, watch: ["docs", "a/b", "."], on: [.git, .agent]))
        #expect(try parse(#"{"on": ["git"]}"#) == PanelRefreshSpec(on: [.git]))
    }

    @Test(arguments: [
        #""often""#, "0", "-5", "[]", #"{"every": "60"}"#, #"{"every": 0}"#, #"{"hidden": "sometimes"}"#, #"{"hidden": true}"#,
        #"{"watch": "docs"}"#, #"{"watch": ["/etc"]}"#, #"{"watch": ["../up"]}"#, #"{"watch": ["a/../../b"]}"#,
        #"{"watch": ["~/x"]}"#, #"{"watch": [""]}"#, #"{"watch": [3]}"#, #"{"on": "git"}"#,
    ])
    func aMistakeIsTheManifestsError(_ json: String) {
        #expect(throws: PanelManifestError.self) { try parse(json) }
    }

    @Test func tooManyWatchPathsIsAnError() {
        let paths = (0...PanelRefreshSpec.maxWatchPaths).map { #""p\#($0)""# }.joined(separator: ",")
        #expect(throws: PanelManifestError.self) { try parse(#"{"watch": [\#(paths)]}"#) }
    }

    @Test func aBadRefreshFailsTheWholeManifest() {
        let manifest = #"{"panelAPI":1,"capabilities":[],"title":"T","run":"./run","refresh":{"hidden":"never"}}"#
        #expect(throws: PanelManifestError.invalid("panel.json's refresh.hidden is backoff, always or paused")) {
            try PanelManifest.parse(Data(manifest.utf8))
        }
    }
}
