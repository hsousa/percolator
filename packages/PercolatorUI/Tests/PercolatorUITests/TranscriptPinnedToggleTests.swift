#if os(macOS)
import AppKit
import Testing
@testable import PercolatorUI

/// #913: pinned to the bottom, an expansion grows downward (unpinned, the toggled row stays under the cursor) and a
/// collapse keeps the rows above in place with transient bottom padding that only shrinks.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptPinnedToggleTests {
    typealias Probe = TranscriptRenderTests.Probe
    typealias Model = TranscriptRenderTests.Model

    static func pinnedProbe(textMotion: Bool = false) async throws -> Probe {
        let model = Model(TranscriptTableBehaviourTests.rows(), hasMore: false)
        model.textMotion = textMotion
        let probe = await Probe(model)
        let coordinator = try #require(probe.coordinator)
        coordinator.reduceMotionOverride = !textMotion
        try #require(coordinator.scroller.pin.isPinned)
        return probe
    }

    /// Toggles `id` and runs its height pass now.
    static func toggle(_ coordinator: TranscriptTableCoordinator, _ id: String) {
        coordinator.rowState.toggle(id, default: false)
        coordinator.runHeightPass()
    }

    static func rowOffset(_ probe: Probe, row: Int) throws -> Double {
        let table = try #require(probe.table)
        let coordinator = try #require(probe.coordinator)
        return Double(table.rect(ofRow: row).minY) - coordinator.visibleTop
    }

    @Test(arguments: [false, true]) func expandingWhilePinnedUnpinsAndKeepsTheToggledRowInPlace(textMotion: Bool) async throws {
        let probe = try await Self.pinnedProbe(textMotion: textMotion)
        let coordinator = try #require(probe.coordinator)
        let tool = try #require(TranscriptTableBehaviourTests.visibleToolRow(probe), "no tool row in view")
        let before = try Self.rowOffset(probe, row: tool.row)
        Self.toggle(coordinator, tool.id)
        #expect(!coordinator.scroller.pin.isPinned)
        #expect(abs(try Self.rowOffset(probe, row: tool.row) - before) < 0.5)
        #expect(!coordinator.bottomPadding.isActive)
    }

    @Test func collapsingWhilePinnedPadsBelowAndKeepsTheRowInPlace() async throws {
        let probe = try await Self.pinnedProbe()
        let coordinator = try #require(probe.coordinator)
        let tool = try #require(TranscriptTableBehaviourTests.visibleToolRow(probe))
        Self.toggle(coordinator, tool.id)
        await probe.scroll(to: coordinator.bottomOffset)
        try #require(coordinator.scroller.pin.isPinned)
        let before = try Self.rowOffset(probe, row: tool.row)
        let top = coordinator.visibleTop
        Self.toggle(coordinator, tool.id)
        #expect(abs(try Self.rowOffset(probe, row: tool.row) - before) < 0.5, "the row moved")
        #expect(abs(coordinator.visibleTop - top) < 0.5)
        #expect(coordinator.bottomPadding.height > 100, "no padding: \(coordinator.bottomPadding)")
        #expect(abs(coordinator.bottomOffset - coordinator.realBottomOffset - coordinator.bottomPadding.height) < 0.5)
    }

    @Test func thePaddingShrinksWithScrollingAndNeverComesBack() async throws {
        let probe = try await Self.pinnedProbe()
        let coordinator = try #require(probe.coordinator)
        let tool = try #require(TranscriptTableBehaviourTests.visibleToolRow(probe))
        Self.toggle(coordinator, tool.id)
        await probe.scroll(to: coordinator.bottomOffset)
        Self.toggle(coordinator, tool.id)
        let granted = coordinator.bottomPadding.height
        try #require(granted > 100)
        await probe.scroll(to: coordinator.visibleTop - 40)
        #expect(abs(coordinator.bottomPadding.height - (granted - 40)) < 0.5)
        // Back down: it does not return.
        await probe.scroll(to: min(coordinator.bottomOffset, coordinator.visibleTop + 400))
        #expect(abs(coordinator.bottomPadding.height - (granted - 40)) < 0.5)
        #expect(abs(coordinator.visibleTop - coordinator.bottomOffset) < 0.5)
        // Scrolled up past the real bottom: gone, and the document ends at the rows again.
        await probe.scroll(to: coordinator.realBottomOffset - 10)
        #expect(!coordinator.bottomPadding.isActive)
        await probe.scroll(to: min(coordinator.bottomOffset, coordinator.visibleTop + 400))
        #expect(!coordinator.bottomPadding.isActive)
        #expect(abs(coordinator.visibleTop - coordinator.realBottomOffset) < 0.5)
    }

    @Test func aCollapseWhileUnpinnedAddsNoPadding() async throws {
        let probe = try await Self.pinnedProbe()
        let coordinator = try #require(probe.coordinator)
        let tool = try #require(TranscriptTableBehaviourTests.visibleToolRow(probe))
        await probe.scroll(to: 0)
        try #require(!coordinator.scroller.pin.isPinned)
        let anchored = try Self.rowOffset(probe, row: tool.row)
        Self.toggle(coordinator, tool.id)
        Self.toggle(coordinator, tool.id)
        #expect(!coordinator.scroller.pin.isPinned)
        #expect(abs(try Self.rowOffset(probe, row: tool.row) - anchored) < 0.5)
        #expect(!coordinator.bottomPadding.isActive)
    }
}
#endif
