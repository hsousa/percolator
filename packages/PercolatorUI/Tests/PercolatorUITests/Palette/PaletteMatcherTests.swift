import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct PaletteMatcherTests {
    @Test func tiersAreExactPrefixBoundarySubstringSubsequence() {
        #expect(PaletteMatcher.match("files", in: "Files")?.tier == .exact)
        #expect(PaletteMatcher.match("fi", in: "Files")?.tier == .prefix)
        #expect(PaletteMatcher.match("di", in: "Show Diff")?.tier == .boundary)
        #expect(PaletteMatcher.match("if", in: "Show Diff")?.tier == .substring)
        #expect(PaletteMatcher.match("sd", in: "Show Diff")?.tier == .subsequence)
        #expect(PaletteMatcher.match("zz", in: "Show Diff") == nil)
        #expect(PaletteMatcher.match("", in: "Show Diff") == PaletteMatch(tier: .all, offsets: []))
    }

    @Test func offsetsAreCharacterOffsetsInTheText() {
        #expect(PaletteMatcher.match("di", in: "Show Diff")?.offsets == [5, 6])
        #expect(PaletteMatcher.match("sd", in: "Show Diff")?.offsets == [0, 5])
        #expect(PaletteMatcher.match("é", in: "café")?.offsets == [3], "a composed character is one offset")
    }

    @Test func paletteBoundariesIncludeSpaceSlashAndDot() {
        for text in ["a b", "a/b", "a.b", "a:b", "a-b", "a_b"] {
            #expect(PaletteMatcher.match("b", in: text)?.tier == .boundary, "\(text)")
        }
    }

    @Test func customBoundariesKeepTheSlashPopoversRules() {
        let slash = SlashPopoverRules.boundaries
        #expect(PaletteMatcher.match("b", in: "a b", boundaries: slash)?.tier == .substring)
        #expect(PaletteMatcher.match("b", in: "a:b", boundaries: slash)?.tier == .boundary)
    }

    @Test func aTooLongQueryMatchesNothing() {
        let long = String(repeating: "a", count: PaletteMatcher.maxQueryLength + 1)
        #expect(PaletteMatcher.match(long, in: long) == nil)
    }

    @Test func keywordsMatchWithoutTitleOffsetsAndNeverBeatTheTitle() {
        let keyword = PaletteMatcher.match("git", title: "Show Diff", keywords: ["git", "changes"])
        #expect(keyword == PaletteMatch(tier: .exact, offsets: []))
        let title = PaletteMatcher.match("di", title: "Show Diff", keywords: ["diff"])
        #expect(title == PaletteMatch(tier: .boundary, offsets: [5, 6]), "a title match keeps its highlight")
        #expect(PaletteMatcher.match("zz", title: "Show Diff", keywords: ["git"]) == nil)
    }

    @Test func rankingIsTierThenUsageThenGivenOrder() {
        let names = ["Review", "Release", "Prerelease", "Pre-review"]
        let ranked = PaletteMatcher.ranked(names, query: "re", usage: ["Release": 2, "Prerelease": 9]) { $0 }
        #expect(ranked.map(\.element) == ["Release", "Review", "Pre-review", "Prerelease"])
    }

    @Test func nonFiniteOrNonPositiveUsageCountsAsUnused() {
        let ranked = PaletteMatcher.ranked(["a", "b", "c"], query: "", usage: ["a": -1, "b": .nan, "c": .infinity]) { $0 }
        #expect(ranked.map(\.element) == ["a", "b", "c"])
    }
}
