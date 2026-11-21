import AppKit
import Testing
@testable import PercolatorUI

/// The table running under a top bar (#886): the top spacer grows by the bar's height and the scroller starts below
/// it, so the first row opens clear of the bar; a pinned view stays at the bottom when the bar changes.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptObscuredTopTests {
    typealias Table = TranscriptTableIncrementalTests

    @Test func theTopSpacerAndScrollerStartBelowTheBar() throws {
        let coordinator = Table.makeCoordinator()
        defer { coordinator.dismantle() }
        coordinator.setObscuredTop(52)
        let driver = Table.conversation(exchanges: 2)
        coordinator.update(Table.input(driver.build(IncrementalTranscript())))
        let tableView = try #require(coordinator.tableView)
        #expect(Double(tableView.rect(ofRow: 0).height) == TranscriptTableCoordinator.edgeInset + 52)
        #expect(coordinator.scrollView?.scrollerInsets.top == 52)
    }

    @Test func aPinnedViewStaysAtTheBottomWhenTheBarChanges() throws {
        let coordinator = Table.makeCoordinator()
        defer { coordinator.dismantle() }
        let driver = Table.conversation(exchanges: 40)
        coordinator.update(Table.input(driver.build(IncrementalTranscript())))
        #expect(coordinator.visibleTop == coordinator.bottomOffset)
        let before = coordinator.bottomOffset
        coordinator.setObscuredTop(52)
        let tableView = try #require(coordinator.tableView)
        #expect(Double(tableView.rect(ofRow: 0).height) == TranscriptTableCoordinator.edgeInset + 52)
        #expect(coordinator.bottomOffset == before + 52)
        #expect(coordinator.visibleTop == coordinator.bottomOffset)
    }
}
