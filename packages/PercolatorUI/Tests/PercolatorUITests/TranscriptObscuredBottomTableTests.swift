import AppKit
import Testing
@testable import PercolatorUI

/// The Mac table under the glass composer (#1105): the bottom spacer grows by the composer's height and the scroller
/// ends above it; a pinned view keeps the end in view as it grows, a scrolled-up one keeps its rows.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptObscuredBottomTableTests {
    typealias Table = TranscriptTableIncrementalTests

    @Test func theBottomSpacerAndScrollerEndAboveTheComposer() throws {
        let coordinator = Table.makeCoordinator()
        defer { coordinator.dismantle() }
        coordinator.setObscuredBottom(120)
        let driver = Table.conversation(exchanges: 2)
        coordinator.update(Table.input(driver.build(IncrementalTranscript())))
        let tableView = try #require(coordinator.tableView)
        #expect(Double(tableView.rect(ofRow: tableView.numberOfRows - 1).height) == TranscriptTableCoordinator.edgeInset + 120)
        #expect(coordinator.scrollView?.scrollerInsets.bottom == 120)
    }

    @Test func aPinnedViewKeepsTheEndAsTheComposerGrows() {
        let coordinator = Table.makeCoordinator()
        defer { coordinator.dismantle() }
        let driver = Table.conversation(exchanges: 40)
        coordinator.update(Table.input(driver.build(IncrementalTranscript())))
        #expect(coordinator.visibleTop == coordinator.bottomOffset)
        let before = coordinator.bottomOffset
        coordinator.setObscuredBottom(90)
        #expect(coordinator.bottomOffset == before + 90)
        #expect(coordinator.visibleTop == coordinator.bottomOffset)
    }

    @Test func aScrolledUpViewKeepsItsRowsAsTheComposerGrows() throws {
        let coordinator = Table.makeCoordinator()
        defer { coordinator.dismantle() }
        let driver = Table.conversation(exchanges: 40)
        coordinator.update(Table.input(driver.build(IncrementalTranscript())))
        let clip = try #require(coordinator.scrollView?.contentView)
        clip.scroll(to: NSPoint(x: 0, y: 200))
        #expect(coordinator.visibleTop == 200)
        coordinator.setObscuredBottom(150)
        #expect(coordinator.visibleTop == 200)
    }
}
