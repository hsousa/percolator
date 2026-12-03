import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The Diff tab at compact width (#441, iPhone): wrap on by default, the navigator as a sheet, 44 pt card headers without
/// folders, Open only on expanded cards, a long-press menu per card. Regular width keeps the Mac layout.
@Suite(.timeLimit(.minutes(1))) struct DiffCompactTests {
    static func file(_ path: String, status: DiffFileStatus = .modified) -> DiffFileSummary {
        DiffFileSummary(path: path, status: status, additions: 2, deletions: 1, hash: "h-\(path)")
    }

    @Test func wrapLinesStartsOnOnlyAtCompactWidth() {
        #expect(DiffReviewState(layout: .compact).wrapLines)
        #expect(!DiffReviewState(layout: .standard).wrapLines)
        // A review made once keeps its own choice whatever the width does later.
        var review = DiffReviewState(layout: .compact)
        review.wrapLines = false
        #expect(!review.wrapLines)
    }

    @Test func compactShowsTheNavigatorAsASheetAndNeverBesideOrOverTheCards() {
        #expect(DiffSurfaceLayout.compact.navigatorIsSheet)
        #expect(!DiffSurfaceLayout.standard.navigatorIsSheet)
        var review = DiffReviewState(layout: .compact)
        review.navigatorShown = true
        #expect(review.navigatorMode(width: 1_200, layout: .compact) == .hidden)
        #expect(review.navigatorMode(width: 1_200, layout: .standard) == .beside)
        #expect(review.navigatorMode(width: 400, layout: .standard) == .overlay)
    }

    @Test func compactHeadersAreTouchTargetsWithoutFolders() {
        #expect(DiffSurfaceLayout.compact.headerMinHeight == 44)
        #expect(DiffSurfaceLayout.standard.headerMinHeight == nil)
        #expect(!DiffSurfaceLayout.compact.showsFolder)
        #expect(DiffSurfaceLayout.standard.showsFolder)
    }

    @Test func compactHidesOpenOnCollapsedCardsOnly() {
        #expect(!DiffSurfaceLayout.compact.showsOpen(collapsed: true))
        #expect(DiffSurfaceLayout.compact.showsOpen(collapsed: false))
        #expect(DiffSurfaceLayout.standard.showsOpen(collapsed: true))
        #expect(DiffSurfaceLayout.standard.showsOpen(collapsed: false))
    }

    @Test func theCardMenuOffersOpenViewedAndCopyPathAsTheHostAllows() {
        #expect(DiffCardMenu.items(isViewed: false, canOpen: true, canCopyPath: true) == [.open, .markViewed, .copyPath])
        #expect(DiffCardMenu.items(isViewed: true, canOpen: true, canCopyPath: true) == [.open, .markNotViewed, .copyPath])
        // No host action: no row that does nothing.
        #expect(DiffCardMenu.items(isViewed: false, canOpen: false, canCopyPath: false) == [.markViewed])
    }

    /// A pick in the sheet asks the cards for the file and closes the sheet; the width rule is untouched.
    @Test func aPickInTheSheetTargetsTheCard() {
        var review = DiffReviewState(layout: .compact)
        review.pickInSheet("Sources/b.swift")
        #expect(review.scrollTarget == "Sources/b.swift")
        #expect(review.navigatorShown == nil)
    }
}
