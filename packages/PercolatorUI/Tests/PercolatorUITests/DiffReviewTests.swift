import CoreGraphics
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The Diff tab's pure rules (#1152): which cards start collapsed and why, a window's review state (hand collapse, Viewed
/// marks keyed by path and hash), the navigator's width rule, file stepping and the card on screen.
@Suite(.timeLimit(.minutes(1))) struct DiffReviewTests {
    static func file(
        _ path: String, _ additions: Int = 1, _ deletions: Int = 0, status: DiffFileStatus = .modified, binary: Bool = false,
        tooLarge: Bool = false, hash: String = "h1"
    ) -> DiffFileSummary {
        DiffFileSummary(path: path, status: status, additions: additions, deletions: deletions, isBinary: binary, tooLarge: tooLarge, hash: hash)
    }

    // MARK: Collapse rules

    @Test func ordinaryFilesStartExpanded() {
        #expect(DiffCollapseRule.reason(for: Self.file("a.swift", 200, 200)) == nil)
        #expect(DiffCollapseRule.reason(for: Self.file("Sources/lock.swift")) == nil)
    }

    @Test func largeDeletedLockGeneratedBinaryAndTooLargeFilesStartCollapsed() {
        #expect(DiffCollapseRule.reason(for: Self.file("a.swift", 300, 101)) == .large(lines: 401))
        #expect(DiffCollapseRule.reason(for: Self.file("a.swift", 0, 12, status: .deleted)) == .deleted)
        #expect(DiffCollapseRule.reason(for: Self.file("apps/x.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")) == .lockFile)
        #expect(DiffCollapseRule.reason(for: Self.file("web/package-lock.json")) == .lockFile)
        #expect(DiffCollapseRule.reason(for: Self.file("Cargo.lock")) == .lockFile)
        #expect(DiffCollapseRule.reason(for: Self.file("go.sum")) == .lockFile)
        #expect(DiffCollapseRule.reason(for: Self.file("apps/mac/Percolator.xcodeproj/project.pbxproj")) == .generated)
        #expect(DiffCollapseRule.reason(for: Self.file("Fonts/Inter.ttf", 0, 0, binary: true)) == .binary)
        #expect(DiffCollapseRule.reason(for: Self.file("fixtures.json", 9_000, 8_000, tooLarge: true)) == .tooLarge)
    }

    @Test func theStrongestReasonWins() {
        // Too large beats everything (no hunks at all), a binary with no preview beats deleted (nothing to show either way).
        #expect(DiffCollapseRule.reason(for: Self.file("Cargo.lock", 900, 0, status: .deleted, tooLarge: true)) == .tooLarge)
        #expect(DiffCollapseRule.reason(for: Self.file("a.bin", 0, 0, status: .deleted, binary: true)) == .binary)
        #expect(DiffCollapseRule.reason(for: Self.file("Cargo.lock", 900, 0, status: .deleted)) == .deleted)
        #expect(DiffCollapseRule.reason(for: Self.file("Cargo.lock", 900, 0)) == .lockFile)
    }

    /// #1153: an image has a preview (before and after), so it starts expanded; a deleted one collapses as deleted and
    /// Show Diff shows its last version.
    @Test func anImageStartsExpandedUnlessDeleted() {
        for name in ["logo.png", "a/b.JPG", "c.jpeg", "d.gif", "e.webp", "f.heic", "g.heif"] {
            #expect(DiffCollapseRule.reason(for: Self.file(name, 0, 0, binary: true)) == nil, "\(name)")
        }
        #expect(DiffCollapseRule.reason(for: Self.file("logo.png", 0, 0, status: .deleted, binary: true)) == .deleted)
        #expect(DiffReviewState().canExpand(Self.file("logo.png", 0, 0, status: .deleted, binary: true)))
        #expect(!DiffReviewState().isCollapsed(Self.file("logo.png", 0, 0, status: .added, binary: true)))
    }

    @Test func onlyReasonsWithHunksOfferShowDiff() {
        #expect(DiffCollapseReason.tooLarge.offersShowDiff == false)
        #expect(DiffCollapseReason.binary.offersShowDiff == false)
        #expect(DiffCollapseReason.deleted.offersShowDiff)
        #expect(DiffCollapseReason.lockFile.offersShowDiff)
        #expect(DiffCollapseReason.generated.offersShowDiff)
        #expect(DiffCollapseReason.large(lines: 500).offersShowDiff)
    }

    @Test func reasonChipsSayWhy() {
        #expect(DiffCollapseReason.tooLarge.label == "Too large to diff")
        #expect(DiffCollapseReason.deleted.label == "Deleted")
        #expect(DiffCollapseReason.lockFile.label == "Lock file")
        #expect(DiffCollapseReason.generated.label == "Generated")
        #expect(DiffCollapseReason.binary.label == "Binary")
        #expect(DiffCollapseReason.large(lines: 508).label == "Large: 508 lines")
    }

    // MARK: Review state

    @Test func aCardFollowsItsRuleUntilCollapsedOrExpandedByHand() {
        var state = DiffReviewState()
        let small = Self.file("a.swift")
        let deleted = Self.file("b.swift", 0, 3, status: .deleted)
        #expect(state.isCollapsed(small) == false)
        #expect(state.isCollapsed(deleted))
        state.toggleCollapsed(small)
        state.toggleCollapsed(deleted)
        #expect(state.isCollapsed(small))
        #expect(state.isCollapsed(deleted) == false)
        state.toggleCollapsed(small)
        #expect(state.isCollapsed(small) == false)
    }

    @Test func cardsWithoutHunksNeverExpand() {
        var state = DiffReviewState()
        let tooLarge = Self.file("f.json", 9_000, 0, tooLarge: true)
        let binary = Self.file("a.bin", binary: true)
        state.toggleCollapsed(tooLarge)
        state.setAllCollapsed(false, files: [binary])
        #expect(state.isCollapsed(tooLarge))
        #expect(state.isCollapsed(binary))
        #expect(state.canExpand(tooLarge) == false)
        #expect(state.canExpand(Self.file("a.swift")))
    }

    @Test func aHandCollapseLapsesWhenTheFileChanges() {
        var state = DiffReviewState()
        state.toggleCollapsed(Self.file("a.swift", hash: "h1"))
        #expect(state.isCollapsed(Self.file("a.swift", hash: "h1")))
        #expect(state.isCollapsed(Self.file("a.swift", hash: "h2")) == false)
    }

    @Test func markingViewedCollapsesTheCardAndTheMarkLapsesWithANewHash() {
        var state = DiffReviewState()
        let file = Self.file("a.swift", hash: "h1")
        state.toggleCollapsed(file)
        state.toggleCollapsed(file)
        state.setViewed(file, true)
        #expect(state.isViewed(file))
        #expect(state.isCollapsed(file))
        let edited = Self.file("a.swift", hash: "h2")
        #expect(state.isViewed(edited) == false)
        #expect(state.isCollapsed(edited) == false)
        // Unticking hands the card back to its rule.
        state.setViewed(file, false)
        #expect(state.isViewed(file) == false)
        #expect(state.isCollapsed(file) == false)
    }

    @Test func aViewedCardCanStillBeExpandedByHand() {
        var state = DiffReviewState()
        let file = Self.file("a.swift")
        state.setViewed(file, true)
        state.toggleCollapsed(file)
        #expect(state.isCollapsed(file) == false)
        #expect(state.isViewed(file))
    }

    @Test func optionClickCollapsesOrExpandsEveryCard() {
        var state = DiffReviewState()
        let files = [Self.file("a.swift"), Self.file("b.swift", 0, 1, status: .deleted), Self.file("c.swift")]
        state.setAllCollapsed(true, files: files)
        #expect(files.allSatisfy { state.isCollapsed($0) })
        state.setAllCollapsed(false, files: files)
        #expect(files.allSatisfy { !state.isCollapsed($0) })
    }

    @Test func viewedProgressCountsOnlyCurrentMarks() {
        var state = DiffReviewState()
        let files = [Self.file("a"), Self.file("b"), Self.file("c")]
        state.setViewed(files[0], true)
        state.setViewed(Self.file("b", hash: "old"), true)
        #expect(state.viewedCount(in: files) == 1)
        #expect(DiffPresentation.viewedProgress(viewed: 1, total: 3) == "1 of 3 viewed")
    }

    @Test func nextNotViewedStartsAfterTheCurrentFileAndWraps() {
        var state = DiffReviewState()
        let files = ["a", "b", "c", "d"].map { Self.file($0) }
        let order = files.map(\.path)
        state.setViewed(files[1], true)
        state.setViewed(files[3], true)
        #expect(state.nextNotViewed(after: "a", order: order, files: files) == "c")
        #expect(state.nextNotViewed(after: "c", order: order, files: files) == "a")
        #expect(state.nextNotViewed(after: nil, order: order, files: files) == "a")
        state.setViewed(files[0], true)
        state.setViewed(files[2], true)
        #expect(state.nextNotViewed(after: "a", order: order, files: files) == nil)
    }

    @Test func pruningDropsMarksOfFilesThatChangedOrWentAway() {
        var state = DiffReviewState()
        state.setViewed(Self.file("a"), true)
        state.setViewed(Self.file("b"), true)
        state.toggleCollapsed(Self.file("c"))
        state.prune(keeping: [Self.file("a"), Self.file("b", hash: "h2")])
        #expect(state.isViewed(Self.file("a")))
        #expect(state.viewedCount(in: [Self.file("a"), Self.file("b"), Self.file("c")]) == 1)
        #expect(state.isCollapsed(Self.file("c")) == false)
    }

    // MARK: Stepping (⌥↓ / ⌥↑)

    @Test func steppingMovesOneFileAndStopsAtTheEnds() {
        let order = ["a", "b", "c"]
        #expect(DiffReviewState.neighbor(of: "a", in: order, offset: 1) == "b")
        #expect(DiffReviewState.neighbor(of: "c", in: order, offset: 1) == nil)
        #expect(DiffReviewState.neighbor(of: "b", in: order, offset: -1) == "a")
        #expect(DiffReviewState.neighbor(of: "a", in: order, offset: -1) == nil)
        #expect(DiffReviewState.neighbor(of: nil, in: order, offset: 1) == "a")
        #expect(DiffReviewState.neighbor(of: "gone", in: order, offset: -1) == "a")
        #expect(DiffReviewState.neighbor(of: nil, in: [], offset: 1) == nil)
    }

    // MARK: Navigator

    @Test func theNavigatorOpensAboveTheThresholdUntilToggled() {
        var state = DiffReviewState()
        #expect(state.navigatorMode(width: 1_200) == .beside)
        #expect(state.navigatorMode(width: 899) == .hidden)
        state.toggleNavigator(width: 1_200)
        #expect(state.navigatorMode(width: 1_200) == .hidden)
        #expect(state.navigatorMode(width: 600) == .hidden)
        state.toggleNavigator(width: 1_200)
        #expect(state.navigatorMode(width: 1_200) == .beside)
        // Shown by hand while narrow: an overlay.
        #expect(state.navigatorMode(width: 600) == .overlay)
    }

    @Test func aPickInTheOverlayClosesItAndHandsTheNavigatorBackToTheWidthRule() {
        var state = DiffReviewState()
        state.toggleNavigator(width: 600)
        #expect(state.navigatorMode(width: 600) == .overlay)
        state.didPickInNavigator(width: 600)
        #expect(state.navigatorMode(width: 600) == .hidden)
        #expect(state.navigatorMode(width: 1_200) == .beside)
        // Beside the cards a pick leaves it open.
        state.didPickInNavigator(width: 1_200)
        #expect(state.navigatorMode(width: 1_200) == .beside)
    }

    // MARK: Card on screen

    @Test func theCardOnScreenIsTheOneUnderTheTopEdge() {
        let cards = [
            DiffScrollSpy.Card(path: "a", minY: 0, maxY: 300),
            DiffScrollSpy.Card(path: "b", minY: 300, maxY: 340),
            DiffScrollSpy.Card(path: "c", minY: 340, maxY: 900),
        ]
        #expect(DiffScrollSpy.current(cards, top: 0) == "a")
        #expect(DiffScrollSpy.current(cards, top: 299.5) == "b")
        #expect(DiffScrollSpy.current(cards, top: 320) == "b")
        #expect(DiffScrollSpy.current(cards, top: 2_000) == "c")
        #expect(DiffScrollSpy.current([], top: 0) == nil)
        // Frames arrive in any order.
        #expect(DiffScrollSpy.current(cards.reversed(), top: 320) == "b")
    }

    /// After a jump the cards re-aim at its target for a few layout passes (estimated heights grow once laid out); nothing
    /// is counted otherwise, so plain scrolling wakes nobody.
    @MainActor @Test func aJumpSettlesOverAFewLayoutPassesThenStops() {
        let spy = DiffSpy()
        spy.report("a", bottom: 100)
        #expect(spy.layoutPasses == 0)
        #expect(spy.nextSettlePass() == nil)
        spy.settle(on: "b", passes: 2)
        spy.report("a", bottom: -20)
        #expect(spy.layoutPasses == 1)
        #expect(spy.nextSettlePass() == "b")
        #expect(spy.nextSettlePass() == "b")
        #expect(spy.nextSettlePass() == nil)
        spy.report("a", bottom: -40)
        #expect(spy.layoutPasses == 1)
    }

    // MARK: Bar

    @Test func theBarTotalsTheChangedLines() {
        let files = [Self.file("a", 3, 1), Self.file("b", 2, 5), Self.file("c.png", 0, 0, binary: true)]
        #expect(DiffPresentation.totals(files) == DiffPresentation.Totals(additions: 5, deletions: 6))
        #expect(DiffPresentation.fileCount(3) == "3 files")
        #expect(DiffPresentation.fileCount(1) == "1 file")
    }

    @Test func aFolderLabelKeepsItsEndWhenCut() {
        #expect(DiffPresentation.folder(of: "packages/UI/Diff/Card.swift") == "packages/UI/Diff")
        #expect(DiffPresentation.folder(of: "README.md") == nil)
        #expect(DiffPresentation.name(of: "packages/UI/Diff/Card.swift") == "Card.swift")
    }
}
