import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorUI

@Suite struct SlashPopoverRulesTests {
    private func rows(
        _ query: String, commands: [String] = [], native: [String] = [], details: [String: SlashCommandDetail] = [:]
    ) -> [SlashRow] {
        SlashPopoverRules.rows(for: query, provider: "claude", commands: commands, native: native, details: details)
    }

    @Test func tiersOrderPrefixBoundarySubstringSubsequence() {
        let names = rows("is", commands: ["ptr:issue", "list", "this", "xixsx"]).map(\.name)
        #expect(names == ["ptr:issue", "list", "this", "xixsx"])
    }

    @Test func prefixBeatsBoundary() {
        #expect(rows("co", commands: ["ptr:commit", "compact", "context"]).map(\.name) == ["compact", "context", "ptr:commit"])
    }

    @Test func boundaryAfterDashAndUnderscore() {
        let names = rows("ru", commands: ["xrun", "a-run", "b_run"]).map(\.name)
        #expect(names == ["a-run", "b_run", "xrun"])
    }

    @Test func nativeFirstWithinTierAndOnceWhenAlsoProvider() {
        let result = rows("c", commands: ["compact", "clear"], native: ["clear"])
        #expect(result.map(\.name) == ["clear", "compact"])
        #expect(result[0].isNative && !result[1].isNative)
        #expect(result[0].accessibilityValue == "builtIn")
        #expect(result[1].accessibilityValue == "claude")
    }

    @Test func emptyQueryListsAllNativeFirstWithNoOffsets() {
        let result = rows("", commands: ["zed", "alpha"], native: ["model"])
        #expect(result.map(\.name) == ["model", "alpha", "zed"])
        #expect(result.allSatisfy { $0.matchedOffsets.isEmpty })
    }

    @Test func offsetsPerTier() {
        #expect(rows("co", commands: ["compact"])[0].matchedOffsets == [0, 1])
        #expect(rows("is", commands: ["ptr:issue"])[0].matchedOffsets == [4, 5])
        #expect(rows("ac", commands: ["compact"])[0].matchedOffsets == [4, 5])
        #expect(rows("cpt", commands: ["compact"])[0].matchedOffsets == [0, 3, 6])
    }

    @Test func caseInsensitiveAndNoMatchIsEmpty() {
        #expect(rows("CO", commands: ["Compact"]).count == 1)
        #expect(rows("zzz", commands: ["compact"]).isEmpty)
    }

    @Test func detailsAttachByNameAndNativeUseLocalDescriptions() {
        let result = rows(
            "", commands: ["context", "plain"], native: ["clear"],
            details: ["context": .init(name: "context", description: "Show", argumentHint: "<x>")]
        )
        #expect(result.first { $0.name == "context" }?.detail?.description == "Show")
        #expect(result.first { $0.name == "context" }?.argumentHint == "<x>")
        #expect(result.first { $0.name == "plain" }?.detail == nil)
        #expect(result.first { $0.name == "clear" }?.detail?.description?.isEmpty == false)
    }

    @Test func wrapAndClamp() {
        #expect(SlashPopoverRules.moved(0, by: -1, count: 3) == 2)
        #expect(SlashPopoverRules.moved(2, by: 1, count: 3) == 0)
        #expect(SlashPopoverRules.moved(1, by: 1, count: 3) == 2)
        #expect(SlashPopoverRules.moved(0, by: 1, count: 0) == 0)
    }

    @Test func wrapAndClampExtremes() {
        #expect(SlashPopoverRules.moved(Int.max, by: Int.max, count: 3) == ((Int.max % 3) * 2) % 3)
        #expect(SlashPopoverRules.moved(Int.min, by: Int.min, count: 3) == (((Int.min % 3 + 3) % 3) * 2) % 3)
        #expect(SlashPopoverRules.moved(-7, by: 0, count: 3) == 2)
        #expect(SlashPopoverRules.moved(5, by: -1, count: 0) == 0)
        #expect(SlashPopoverRules.moved(5, by: -1, count: -2) == 0)
    }

    @Test func nonNativeRowsCarryTheProviderID() {
        let result = SlashPopoverRules.rows(for: "", provider: "codex", commands: ["review"], native: ["clear"], details: [:])
        #expect(result.map(\.accessibilityValue) == ["builtIn", "codex"])
    }

    @Test func aNativeNameThatIsNotAvailableStaysTheProviders() {
        let result = rows("mod", commands: ["model"])
        #expect(result.map(\.name) == ["model"])
        #expect(result.allSatisfy { !$0.isNative })
    }

    private func key(_ text: String, _ start: Int, _ end: Int) -> SlashDismissal {
        SlashDismissal(text: text, range: text.index(text.startIndex, offsetBy: start)..<text.index(text.startIndex, offsetBy: end))
    }

    @Test func noRowsMeansNoPopover() {
        #expect(SlashPopoverRules.visible([], at: key("/zzz", 0, 4), dismissed: nil) == nil)
        #expect(SlashPopoverRules.visible([], at: key("/zzz", 0, 4), dismissed: key("/zzz", 0, 4)) == nil)
    }

    @Test func escDismissesOnlyTheTextAndTokenItWasPressedOn() {
        let shown = rows("co", commands: ["compact", "context"])
        #expect(SlashPopoverRules.visible(shown, at: key("/co", 0, 3), dismissed: key("/co", 0, 3)) == nil)
        #expect(SlashPopoverRules.visible(shown, at: key("/co", 0, 3), dismissed: key("/c", 0, 2)) == shown)
        #expect(SlashPopoverRules.visible(shown, at: key("/co", 0, 3), dismissed: nil) == shown)
        // Same text, the caret now in the other token: shown again.
        let text = "/co and /co"
        #expect(SlashPopoverRules.visible(shown, at: key(text, 8, 11), dismissed: key(text, 0, 3)) == shown)
        #expect(SlashPopoverRules.visible(shown, at: key(text, 8, 11), dismissed: key(text, 8, 11)) == nil)
    }

    @Test func aDismissalComparesByOffsetNotByIndexEncoding() {
        let native = "é /co"
        let bridged = String(NSString(string: native))
        let nativeKey = SlashDismissal(text: native, range: native.index(native.startIndex, offsetBy: 2)..<native.endIndex)
        let bridgedKey = SlashDismissal(text: bridged, range: bridged.index(bridged.startIndex, offsetBy: 2)..<bridged.endIndex)
        #expect(nativeKey == bridgedKey)
    }

    // MARK: Picks mid-prompt (#269)

    private func token(_ text: String, caret: Int? = nil) throws -> SlashToken {
        let index = caret.map { text.index(text.startIndex, offsetBy: $0) } ?? text.endIndex
        return try #require(SlashCommands.token(in: text, caret: index))
    }

    private func caretOffset(_ pick: SlashPick) -> Int { pick.text.distance(from: pick.text.startIndex, to: pick.caret) }

    @Test func returnAndClickMidPromptOnlyComplete() throws {
        let clear = rows("clea", native: ["clear"])[0]
        #expect(SlashPopoverRules.picked(clear, forceComplete: false).runs, "alone, /clea + Return would run /clear")
        for text in ["run /clea", "/clea please", "a\n/clea"] {
            let pick = SlashPopoverRules.pick(clear, token: try token(text, caret: text.hasPrefix("/") ? 5 : nil), in: text, forceComplete: false)
            #expect(!pick.runs, "\(text): Return mid-prompt never runs")
        }
        let pick = SlashPopoverRules.pick(clear, token: try token("run /clea"), in: "run /clea", forceComplete: false)
        #expect(pick.text == "run /clear ")
        #expect(caretOffset(pick) == 11)
    }

    @Test func aWholeFieldPickStillRunsOrCompletesAsBefore() throws {
        let clear = rows("clea", native: ["clear"])[0]
        let run = SlashPopoverRules.pick(clear, token: try token("/clea"), in: "/clea", forceComplete: false)
        #expect(run == SlashPick(text: "/clear", caret: "/clear".endIndex, runs: true))
        let tab = SlashPopoverRules.pick(clear, token: try token("/clea"), in: "/clea", forceComplete: true)
        #expect(tab.text == "/clear " && !tab.runs && caretOffset(tab) == 7)
        let model = rows("mod", native: ["model"])[0]
        let hinted = SlashPopoverRules.pick(model, token: try token("/mod"), in: "/mod", forceComplete: false)
        #expect(hinted.text == "/model " && !hinted.runs)
    }

    @Test func aPickInTheMiddleOfATokenReplacesTheWholeToken() throws {
        let compact = rows("co", commands: ["compact"])[0]
        let text = "x /cozz y"
        let pick = SlashPopoverRules.pick(compact, token: try token(text, caret: 5), in: text, forceComplete: true)
        #expect(pick.text == "x /compact y")
        #expect(caretOffset(pick) == 11, "the caret lands after the kept space")
    }

    @Test func theHighlightFollowsItsRowWhenTheRowsChangeUnderIt() {
        // claude's list arrives while `/c` shows with /context highlighted: a row lands above it, the highlight stays on it.
        let before = rows("c", commands: ["compact", "context"])
        let after = rows("c", commands: ["clear", "compact", "context"])
        #expect(SlashPopoverRules.highlightedIndex("context", in: before) == 1)
        #expect(SlashPopoverRules.highlightedIndex("context", in: after) == 2)
        #expect(SlashPopoverRules.highlightedIndex("gone", in: after) == 0, "a row no longer listed falls back to the first")
        #expect(SlashPopoverRules.highlightedIndex(nil, in: after) == 0)
        #expect(SlashPopoverRules.highlightedIndex("context", in: []) == 0)
    }

    @Test func anExactNameRanksFirstAboveNativeAndPrefixRows() {
        let result = rows("term", commands: ["term", "terminator"], native: ["terminal"])
        #expect(result.map(\.name) == ["term", "terminal", "terminator"])
        #expect(result[0].matchTier == .exact)
        #expect(result[0].matchedOffsets == [0, 1, 2, 3])
        #expect(SlashPopoverRules.picked(result[0], forceComplete: false) == ("/term", true), "Return runs the project's /term")
        #expect(rows("TERM", commands: ["term"], native: ["terminal"])[0].name == "term", "exact is case-insensitive")
    }

    @Test func returnOnlyCompletesForAnEmptyQuery() {
        let result = rows("", commands: ["compact"], native: ["clear"])
        #expect(result.allSatisfy { $0.matchTier == .all })
        #expect(result[0].name == "clear")
        #expect(SlashPopoverRules.pickAction(for: result[0]) == .complete)
        #expect(SlashPopoverRules.picked(result[0], forceComplete: false) == ("/clear ", false), "`/` + Return never runs /clear")
    }

    @Test func returnOnlyCompletesASubsequenceOrSubstringMatch() {
        for typo in ["clr", "cer"] {
            let row = rows(typo, native: ["clear"])[0]
            #expect(row.matchTier == .subsequence)
            #expect(SlashPopoverRules.picked(row, forceComplete: false) == ("/clear ", false), "/\(typo) + Return never runs /clear")
        }
        let substring = rows("lea", native: ["clear"])[0]
        #expect(substring.matchTier == .substring)
        #expect(SlashPopoverRules.picked(substring, forceComplete: false) == ("/clear ", false))
    }

    @Test func returnRunsAPrefixOrBoundaryMatchWithoutAHint() {
        let prefix = rows("clea", native: ["clear"])[0]
        #expect(prefix.matchTier == .prefix)
        #expect(SlashPopoverRules.picked(prefix, forceComplete: false) == ("/clear", true))
        let boundary = rows("iss", commands: ["ptr:issue"])[0]
        #expect(boundary.matchTier == .boundary)
        #expect(SlashPopoverRules.picked(boundary, forceComplete: false) == ("/ptr:issue", true))
        let exactWithHint = rows("model", native: ["model"])[0]
        #expect(exactWithHint.matchTier == .exact)
        #expect(SlashPopoverRules.picked(exactWithHint, forceComplete: false) == ("/model ", false), "a hint still only completes")
    }

    @Test func pickingRunsABareCommandAndOnlyCompletesOneTakingAnArgument() {
        let bare = SlashRow(name: "clear", isNative: true, provider: "claude", detail: nil, matchedOffsets: [])
        let hinted = SlashRow(
            name: "model", isNative: true, provider: "claude", detail: .init(name: "model", argumentHint: "[model]"),
            matchedOffsets: [])
        #expect(SlashPopoverRules.picked(bare, forceComplete: false) == ("/clear", true))
        #expect(SlashPopoverRules.picked(bare, forceComplete: true) == ("/clear ", false))
        #expect(SlashPopoverRules.picked(hinted, forceComplete: false) == ("/model ", false))
        #expect(SlashPopoverRules.picked(hinted, forceComplete: true) == ("/model ", false))
    }

    @Test func pickActionDependsOnHint() {
        func row(_ hint: String?) -> SlashRow {
            SlashRow(name: "a", isNative: false, provider: "claude", detail: .init(name: "a", argumentHint: hint), matchedOffsets: [])
        }
        #expect(SlashPopoverRules.pickAction(for: row(nil)) == .completeAndRun)
        #expect(SlashPopoverRules.pickAction(for: row("<n>")) == .complete)
        #expect(SlashPopoverRules.pickAction(for: row("")) == .completeAndRun)
        let bare = SlashRow(name: "a", isNative: false, provider: "claude", detail: nil, matchedOffsets: [])
        #expect(SlashPopoverRules.pickAction(for: bare) == .completeAndRun)
    }

    @Test func everyNativeNameHasADetail() {
        for name in NativeCommand.names {
            let detail = SlashNativeDetails.detail(for: name)
            #expect(detail.name == name)
            #expect(detail.description?.isEmpty == false)
        }
        #expect(SlashNativeDetails.detail(for: "effort").argumentHint == "[level]")
        #expect(SlashNativeDetails.detail(for: "model").argumentHint == "[model]")
        #expect(SlashNativeDetails.detail(for: "permissions").argumentHint == "[mode]")
        #expect(SlashNativeDetails.detail(for: "clear").argumentHint == nil)
        #expect(SlashNativeDetails.detail(for: "terminal").argumentHint == nil)
    }

    @Test func duplicatesOnceAndEmptyNamesFiltered() {
        let result = rows("", commands: ["a", "a", "", "b", "b"], native: ["", "clear", "clear"])
        #expect(result.map(\.name) == ["clear", "a", "b"])
        #expect(rows("a", commands: ["a", "a"]).count == 1)
    }

    @Test func overlongQueryIsEmpty() {
        let long = String(repeating: "a", count: 129)
        #expect(rows(long, commands: [String(repeating: "a", count: 200)]).isEmpty)
        let huge = String(repeating: "ab", count: 50_000)
        #expect(rows(huge, commands: [huge]).isEmpty)
        let atCap = String(repeating: "a", count: 128)
        #expect(rows(atCap, commands: [atCap]).map(\.name) == [atCap])
    }

    @Test func slashInQueryIsLiteral() {
        #expect(rows("/co", commands: ["compact"]).isEmpty)
        #expect(rows("/co", commands: ["x/co"])[0].matchedOffsets == [1, 2, 3])
    }

    @Test func nonASCIIOffsetsStayInsideTheName() {
        for name in ["İstanbul", "straße", "Ünïcödé", "e\u{301}cole", "👩‍👩‍👧x"] {
            for query in ["i", "İ", "s", "ß", "SS", "x", "c", "e", "ö"] {
                for row in rows(query, commands: [name]) {
                    #expect(row.matchedOffsets.allSatisfy { $0 >= 0 && $0 < name.count })
                    #expect(row.matchedOffsets.count == query.count)
                }
            }
        }
        #expect(rows("ß", commands: ["straße"])[0].matchedOffsets == [4])
        #expect(rows("x", commands: ["👩‍👩‍👧x"])[0].matchedOffsets == [1])
        #expect(rows("STRASSE", commands: ["straße"]).isEmpty)
    }

    // MARK: Placement

    @Test func theHeightCapIsTheRoomAboveTheCapsuleLessTheGapAndTopMargin() {
        let kept = Double(SlashPopoverPlacement.gap + SlashPopoverPlacement.topMargin)
        let cap = { (top: Double) in Double(SlashPopoverPlacement.maxHeight(capsuleTop: top)) }
        #expect(cap(500) == 500 - kept)
        #expect(cap(kept) == 0)
        #expect(cap(kept - 1) == 0, "never negative")
        #expect(cap(0) == 0, "not measured yet")
    }

    @Test func theListShowsUpToEightRowsShortenedToTheRoomButNeverBelowOne() {
        let list = { (count: Int, available: Double) in
            Double(SlashPopoverPlacement.listHeight(rowCount: count, rowHeight: 24, padding: 4, available: available))
        }
        #expect(list(3, 1000) == 3 * 24 + 8, "a short list takes its own height")
        #expect(list(20, 1000) == 8 * 24 + 8, "at most eight rows")
        #expect(list(20, 100) == 100, "a short window shortens the list")
        #expect(list(20, 10) == 24 + 8, "one row at least")
        #expect(list(20, -50) == 24 + 8, "even with no room at all")
        #expect(list(0, 1000) == 8, "no rows: just the padding")
    }

    @Test func theRowsTextLinesUpWithTheField() {
        #expect(SlashPopoverPlacement.textInset == Spacing.xs + Spacing.s)
        #expect(SlashPopoverPlacement.textInset > 0)
    }
}
