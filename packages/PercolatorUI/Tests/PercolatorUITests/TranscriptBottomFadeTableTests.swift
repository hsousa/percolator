import AppKit
import Testing
@testable import PercolatorUI

/// The table's bottom fade (#949) follows where the view is scrolled: off when pinned, on while rows lie below the edge.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptBottomFadeTableTests {
    typealias Table = TranscriptTableIncrementalTests

    private func longTable() -> TranscriptTableCoordinator {
        let coordinator = Table.makeCoordinator()
        coordinator.update(Table.input(Table.conversation(exchanges: 40).build(IncrementalTranscript())))
        return coordinator
    }

    @Test func theMaskIsOnOnlyWhileRowsLieBelowTheEdge() throws {
        let coordinator = longTable()
        defer { coordinator.dismantle() }
        let scrollView = try #require(coordinator.scrollView)
        coordinator.updateBottomFade()
        #expect(scrollView.layer?.mask == nil)

        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 0))
        let mask = try #require(scrollView.layer?.mask)
        #expect(mask.frame == scrollView.bounds)
        let gradient = try #require(mask.sublayers?.first as? CAGradientLayer)
        let colors = try #require(gradient.colors as? [CGColor])
        #expect(colors.map(\.alpha) == [0, 1])
        // The clear end sits on the visual bottom, whichever way the layer's contents are oriented.
        let flipped = scrollView.layer?.contentsAreFlipped() ?? false
        #expect(gradient.startPoint.y == (flipped ? 1 : 0))

        // A wider view with the same height and strength: the mask must still cover it.
        scrollView.setFrameSize(NSSize(width: scrollView.frame.width + 200, height: scrollView.frame.height))
        scrollView.tile()
        coordinator.updateBottomFade()
        #expect(scrollView.layer?.mask?.frame == scrollView.bounds)

        scrollView.contentView.scroll(to: NSPoint(x: 0, y: coordinator.bottomOffset))
        #expect(scrollView.layer?.mask == nil)
    }

    @Test func theScrollerKeepsItsFullStrength() throws {
        let coordinator = longTable()
        defer { coordinator.dismantle() }
        let scrollView = try #require(coordinator.scrollView)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 0))
        let scroller = try #require(scrollView.verticalScroller)
        let strip = try #require(scrollView.layer?.mask?.sublayers?.last)
        #expect(strip.backgroundColor?.alpha == 1)
        #expect(strip.frame.minX == scroller.frame.minX)
        #expect(strip.frame.width == scroller.frame.width)
        #expect(strip.frame.height == scrollView.bounds.height)
    }

    /// Jump to latest and every other scroll the table makes itself (no bounds notification handling).
    @Test func theTablesOwnScrollsUpdateTheFade() throws {
        let coordinator = longTable()
        defer { coordinator.dismantle() }
        let scrollView = try #require(coordinator.scrollView)
        coordinator.scroll(to: 0)
        #expect(scrollView.layer?.mask != nil)
        coordinator.scroll(to: coordinator.bottomOffset)
        #expect(scrollView.layer?.mask == nil)
    }

    @Test func theBlankSpaceUnderTheLastRowDoesNotFade() throws {
        let coordinator = longTable()
        defer { coordinator.dismantle() }
        let scrollView = try #require(coordinator.scrollView)
        coordinator.scroll(to: coordinator.bottomOffset - TranscriptTableCoordinator.edgeInset)
        #expect(scrollView.layer?.mask == nil)
    }
}
