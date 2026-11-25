import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct SlashPopoverRulesTests {
    private func rows(
        _ query: String, commands: [String] = [], native: [String] = [], details: [String: SlashCommandDetail] = [:],
        usage: [String: Double] = [:]
    ) -> [SlashRow] {
        SlashPopoverRules.rows(for: query, provider: "claude", commands: commands, native: native, details: details, usage: usage)
    }

    // MARK: Usage order (#824)

    @Test func theMostUsedCommandsRankFirstInAnEmptyList() {
        let names = rows("", commands: ["compact", "ptr:done", "ptr:issue", "review"], native: ["clear", "model"],
                         usage: ["ptr:issue": 9, "ptr:done": 4.5, "model": 1]).map(\.name)
        #expect(names == ["ptr:issue", "ptr:done", "model", "clear", "compact", "review"])
    }

    @Test func unusedCommandsKeepNativeFirstThenAlphabetical() {
        let names = rows("", commands: ["b", "a"], native: ["model", "clear"], usage: ["zzz": 3]).map(\.name)
        #expect(names == ["clear", "model", "a", "b"], "a usage entry for an unlisted command changes nothing")
    }

    @Test func equalScoresFallBackToNativeThenAlphabetical() {
        let names = rows("", commands: ["b", "a"], native: ["model"], usage: ["a": 2, "b": 2, "model": 2]).map(\.name)
        #expect(names == ["model", "a", "b"])
    }

    @Test func matchQualityBeatsUsageWhichOrdersWithinATier() {
        // "re": "review" and "release" are prefix matches, "ptr:refresh" a boundary one, "score" a substring.
        let names = rows("re", commands: ["review", "release", "ptr:refresh", "score"], usage: ["score": 50, "ptr:refresh": 20, "review": 1])
            .map(\.name)
        #expect(names == ["review", "release", "ptr:refresh", "score"])
        let exact = rows("review", commands: ["review", "reviewer"], usage: ["reviewer": 99]).map(\.name)
        #expect(exact == ["review", "reviewer"], "an exact name stays first")
    }

    @Test func aNonPositiveOrNonFiniteScoreCountsAsUnused() {
        let names = rows("", commands: ["a", "b", "c"], usage: ["a": -1, "b": .nan, "c": .infinity]).map(\.name)
        #expect(names == ["a", "b", "c"])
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

    @Test func theListShowsUpToFiveRowsShortenedToTheRoomButNeverBelowOne() {
        let list = { (count: Int, available: Double) in
            Double(SlashPopoverPlacement.listHeight(rowCount: count, rowHeight: 24, padding: 4, available: available))
        }
        #expect(list(3, 1000) == 3 * 24 + 8, "a short list takes its own height")
        #expect(SlashPopoverPlacement.maxVisibleRows == 5)
        #expect(list(5, 1000) == 5 * 24 + 8)
        #expect(list(20, 1000) == 5 * 24 + 8, "at most five rows (the rest scroll)")
        #expect(list(20, 100) == 100, "a short window shortens the list")
        #expect(list(20, 10) == 24 + 8, "one row at least")
        #expect(list(20, -50) == 24 + 8, "even with no room at all")
        #expect(list(0, 1000) == 8, "no rows: just the padding")
    }

    @Test func theRowsTextLinesUpWithTheField() {
        #expect(SlashPopoverPlacement.textInset == Spacing.xs + Spacing.s)
        #expect(SlashPopoverPlacement.textInset > 0)
    }

    // MARK: Following the token (#280)

    private typealias Placement = SlashPopoverPlacement
    private let inset = SlashPopoverPlacement.textInset, gap = SlashPopoverPlacement.gap
    private let top = SlashPopoverPlacement.topMargin, bottomMargin = SlashPopoverPlacement.bottomMargin
    /// A 600pt capsule low in an 800pt surface, its one-line field 20pt tall.
    private let capsule = CGRect(x: 100, y: 600, width: 600, height: 80)
    private let field = CGRect(x: 120, y: 616, width: 520, height: 20)

    private func frame(
        anchor: CGRect?, field: CGRect? = nil, capsule: CGRect? = nil, layer: CGFloat = 800, preferred: CGFloat = 150
    ) -> Placement.Frame {
        Placement.frame(anchor: anchor, field: field ?? self.field, capsule: capsule ?? self.capsule, layerHeight: layer, preferredHeight: preferred)
    }

    @Test func withoutAnAnchorItSitsAtTheFieldsEdgeAboveTheCapsuleAsBefore() {
        let placed = frame(anchor: nil)
        #expect(placed == Placement.Frame(
            leading: field.minX - inset, width: ContentWidth.slashPopover, edge: .above, inset: capsule.minY - gap,
            maxHeight: Placement.maxHeight(capsuleTop: capsule.minY)))
    }

    @Test func itsRowsSlashLinesUpWithTheTokensOnTheFirstLine() {
        let placed = frame(anchor: CGRect(x: 300, y: 616, width: 8, height: 20))
        #expect(placed.leading == 300 - inset)
        #expect(placed.width == ContentWidth.slashPopover)
        #expect(placed.edge == .above)
        #expect(placed.inset == capsule.minY - gap, "a first-line token keeps the popover above the capsule")
        #expect(placed.maxHeight == capsule.minY - gap - top)
    }

    @Test func nearTheTrailingEdgeItNarrowsBeforeItMovesAndStaysWithinTheCapsule() {
        // 700 − 360 = 340 is where a full-width popover would have to start: a `/` further right keeps its spot, narrower.
        let narrowed = frame(anchor: CGRect(x: 450, y: 616, width: 8, height: 20))
        #expect(narrowed.leading == 450 - inset, "still in line with the `/`")
        #expect(narrowed.width == capsule.maxX - (450 - inset))
        #expect(narrowed.width < ContentWidth.slashPopover && narrowed.width >= Placement.minWidth)
        let right = frame(anchor: CGRect(x: 690, y: 616, width: 8, height: 20))
        #expect(right.leading == capsule.maxX - Placement.minWidth, "at its narrowest it moves left")
        #expect(right.width == Placement.minWidth)
        #expect(right.leading + right.width == capsule.maxX, "its trailing edge stays within the capsule")
        let left = frame(anchor: CGRect(x: 50, y: 616, width: 8, height: 20))
        #expect(left.leading == capsule.minX)
        let atStart = frame(anchor: CGRect(x: 102, y: 616, width: 8, height: 20))
        #expect(atStart.leading == capsule.minX, "never left of the capsule")
    }

    @Test func aNarrowCapsuleLinesUpWhileTheMinimumWidthFitsElseItsLeadingEdge() {
        let narrow = CGRect(x: 100, y: 600, width: 300, height: 80)
        let fits = frame(anchor: CGRect(x: 160, y: 616, width: 8, height: 20), capsule: narrow)
        #expect(fits.leading == 160 - inset, "in line with the `/`: 252pt to the trailing edge still fits")
        #expect(fits.width == narrow.maxX - fits.leading)
        let tight = frame(anchor: CGRect(x: 250, y: 616, width: 8, height: 20), capsule: narrow)
        #expect(tight.leading == narrow.maxX - Placement.minWidth)
        #expect(tight.width == Placement.minWidth)
        let tiny = CGRect(x: 100, y: 600, width: 200, height: 80)
        let pinned = frame(anchor: CGRect(x: 250, y: 616, width: 8, height: 20), capsule: tiny)
        #expect(pinned.leading == tiny.minX, "narrower than the minimum: as wide as the capsule")
        #expect(pinned.width == tiny.width)
    }

    @Test func aTokenOnALowerLineSitsRightAboveItsLine() {
        let tall = CGRect(x: 120, y: 576, width: 520, height: 60)
        let capsule = CGRect(x: 100, y: 560, width: 600, height: 120)
        let placed = frame(anchor: CGRect(x: 200, y: 616, width: 8, height: 20), field: tall, capsule: capsule)
        #expect(placed.edge == .above)
        #expect(placed.inset == 616 - gap)
        #expect(placed.maxHeight == 616 - gap - top)
        let first = frame(anchor: CGRect(x: 200, y: 576, width: 8, height: 20), field: tall, capsule: capsule)
        #expect(first.inset == capsule.minY - gap, "the first line: above the capsule")
    }

    /// The composer's text view insets its text vertically (#947): the first line starts below the field's top.
    @Test func theFirstLineBelowTheFieldsInsetIsStillTheFirstLine() {
        let inset = CGRect(x: 120, y: 576, width: 520, height: 70)
        let capsule = CGRect(x: 100, y: 560, width: 600, height: 120)
        let first = frame(anchor: CGRect(x: 200, y: 581, width: 8, height: 20), field: inset, capsule: capsule)
        #expect(first.inset == capsule.minY - gap, "above the capsule, not over it")
        let second = frame(anchor: CGRect(x: 200, y: 601, width: 8, height: 20), field: inset, capsule: capsule)
        #expect(second.inset == 601 - gap, "the second line: right above it")
        let scrolled = frame(anchor: CGRect(x: 200, y: 588, width: 8, height: 20), field: inset, capsule: capsule)
        #expect(scrolled.inset == 588 - gap, "a lower line scrolled partly up is no first line")
    }

    @Test func aLineScrolledOutOfViewIsHeldAtTheFieldsEdge() {
        let tall = CGRect(x: 120, y: 576, width: 520, height: 60)
        let capsule = CGRect(x: 100, y: 560, width: 600, height: 120)
        let below = frame(anchor: CGRect(x: 200, y: 700, width: 8, height: 20), field: tall, capsule: capsule)
        #expect(below.inset == tall.maxY - 20 - gap, "a line below the visible rect: its last line")
        let above = frame(anchor: CGRect(x: 200, y: 500, width: 8, height: 20), field: tall, capsule: capsule)
        #expect(above.inset == capsule.minY - gap, "a line scrolled above: the first line")
    }

    @Test func itFlipsBelowTheLineWhenThereIsNoRoomAbove() {
        let high = CGRect(x: 100, y: 40, width: 600, height: 80)
        let field = CGRect(x: 120, y: 56, width: 520, height: 20)
        let placed = frame(anchor: CGRect(x: 300, y: 56, width: 8, height: 20), field: field, capsule: high)
        #expect(placed.edge == .below)
        #expect(placed.inset == 76 + gap, "its top just under the token's line")
        #expect(placed.maxHeight == 800 - (76 + gap) - bottomMargin)
        #expect(placed.leading == 300 - inset)
    }

    @Test func itStaysAboveWhenThereIsEnoughRoomOrBelowIsNoBetter() {
        let high = CGRect(x: 100, y: 40, width: 600, height: 50)
        let field = CGRect(x: 120, y: 56, width: 520, height: 20)
        let anchor = CGRect(x: 300, y: 56, width: 8, height: 20)
        let cramped = frame(anchor: anchor, field: field, capsule: high, layer: 100)
        #expect(cramped.edge == .above, "less room below than above")
        #expect(cramped.maxHeight == 40 - gap - top)
        let enough = frame(anchor: anchor, field: field, capsule: high, preferred: 20)
        #expect(enough.edge == .above, "room above for what it wants")
    }

    /// The side depends on the geometry only: the preferred height is the most the popover could need (all visible rows
    /// and a footer), so typing (fewer rows, a footer coming or going) never flips it.
    @Test func typingNeverFlipsTheSide() {
        let preferred = Placement.preferredHeight(rowHeight: 24)
        // Room above between one row's height and the full popover's: a row-count-based rule would flip as rows narrow.
        let capsule = CGRect(x: 100, y: 120, width: 600, height: 80)
        let field = CGRect(x: 120, y: 136, width: 520, height: 20)
        let anchor = CGRect(x: 300, y: 136, width: 8, height: 20)
        let roomAbove = Placement.maxHeight(capsuleTop: capsule.minY)
        #expect(roomAbove > 24 + 2 * Spacing.xs && roomAbove < preferred)
        let placed = Placement.frame(anchor: anchor, field: field, capsule: capsule, layerHeight: 800, preferredHeight: preferred)
        #expect(placed.edge == .below)
        #expect(Placement.preferredHeight(rowHeight: 24) == preferred, "no row count or footer in it: the same while typing")
    }

    @Test func nonFiniteAndZeroInputsNeverGiveNegativeOrNaNPlacements() {
        let zero = Placement.frame(anchor: .zero, field: .zero, capsule: .zero, layerHeight: 0, preferredHeight: 150)
        #expect(zero == Placement.Frame(leading: 0, width: 0, edge: .above, inset: 0, maxHeight: 0))
        let unmeasured = Placement.frame(anchor: nil, field: .zero, capsule: .zero, layerHeight: 0, preferredHeight: 0)
        #expect(unmeasured == Placement.Frame(leading: 0, width: 0, edge: .above, inset: 0, maxHeight: 0))
        let nan = CGFloat.nan, inf = CGFloat.infinity
        for anchor in [CGRect(x: nan, y: nan, width: nan, height: nan), CGRect(x: inf, y: -inf, width: 1, height: 1), CGRect.null] {
            for layer in [800, nan, -50] {
                let placed = Placement.frame(anchor: anchor, field: field, capsule: capsule, layerHeight: layer, preferredHeight: nan)
                #expect(placed.leading.isFinite && placed.width.isFinite && placed.inset.isFinite && placed.maxHeight.isFinite)
                #expect(placed.inset >= 0 && placed.maxHeight >= 0 && placed.width >= 0)
                #expect(placed.leading >= capsule.minX && placed.leading + placed.width <= capsule.maxX)
            }
        }
        let negative = frame(
            anchor: CGRect(x: 300, y: -40, width: 8, height: -20), field: CGRect(x: 120, y: -30, width: 520, height: 20),
            capsule: CGRect(x: 100, y: -50, width: 600, height: 80))
        #expect(negative.inset >= 0 && negative.maxHeight >= 0)
    }

    @Test func thePreferredHeightIsAllVisibleRowsAtTheScaledHeightPlusAFooter() {
        let chrome = 2 * Spacing.xs + Placement.footerEstimate
        #expect(Placement.preferredHeight(rowHeight: 24) == CGFloat(Placement.maxVisibleRows) * 24 + chrome)
        #expect(Placement.preferredHeight(rowHeight: 30) == CGFloat(Placement.maxVisibleRows) * 30 + chrome, "Dynamic Type")
        #expect(Placement.preferredHeight(rowHeight: -4) == chrome)
        #expect(Placement.preferredHeight(rowHeight: .nan) == chrome)
    }

    // MARK: Anchor matching (#280)

    @Test func theTokensOffsetIsUTF16EvenAfterNonASCIIAndAChip() throws {
        let text = "héllo 🎉 [Image #1] /co x"
        let caret = try #require(text.firstRange(of: "/co")).upperBound
        let token = try #require(SlashCommands.token(in: text, caret: caret))
        let offset = SlashAnchorRules.offset(of: token, in: text)
        #expect(offset == "héllo 🎉 [Image #1] ".utf16.count)
        #expect(offset == 20, "é is one UTF-16 unit, 🎉 two; the chip counts as its token text")
        #expect((text as NSString).character(at: offset) == UInt16(UInt8(ascii: "/")))
        let leading = try #require(SlashCommands.token(in: "/c", caret: "/c".endIndex))
        #expect(SlashAnchorRules.offset(of: leading, in: "/c") == 0)
    }

    @Test func aReportIsUsedOnlyForItsOffsetAndTheSameTextBeforeIt() {
        let rect = CGRect(x: 40, y: 0, width: 8, height: 17)
        let text = "go /co"
        let report = ComposerAnchor(offset: 3, text: text, rect: rect)
        #expect(SlashAnchorRules.anchor(for: report, offset: 3, in: text) == .at(rect))
        #expect(SlashAnchorRules.anchor(for: report, offset: 3, in: "go /compact") == .at(rect), "typing after the `/` keeps it")
        #expect(SlashAnchorRules.anchor(for: nil, offset: 3, in: text) == .pending, "nothing measured yet")
        #expect(SlashAnchorRules.anchor(for: report, offset: 0, in: "/c") == .pending, "another token's offset: stale")
        #expect(SlashAnchorRules.anchor(for: report, offset: 3, in: "GO /co") == .pending, "an edit ahead of the token: stale")
        let failed = ComposerAnchor(offset: 3, text: text, rect: nil)
        #expect(SlashAnchorRules.anchor(for: failed, offset: 3, in: text) == .unmeasured, "measured but no rect: the field's edge")
        let short = ComposerAnchor(offset: 9, text: text, rect: rect)
        #expect(short.prefix.count == text.utf16.count)
        #expect(SlashAnchorRules.anchor(for: short, offset: 9, in: text + "abc /x") == .pending, "measured beyond the field's text")
        #expect(SlashAnchorRules.anchor(for: ComposerAnchor(offset: -1, text: text, rect: rect), offset: -1, in: text) == .pending)
    }

    @Test func anAnchorMovesToGlobalCoordinatesOnlyWhenItHasARect() {
        let rect = CGRect(x: 1, y: 2, width: 3, height: 4)
        #expect(SlashAnchor.at(rect).offsetBy(dx: 10, dy: 20) == .at(CGRect(x: 11, y: 22, width: 3, height: 4)))
        #expect(SlashAnchor.pending.offsetBy(dx: 10, dy: 20) == .pending)
        #expect(SlashAnchor.unmeasured.offsetBy(dx: 10, dy: 20).rect == nil)
    }
}
