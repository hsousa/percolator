#if os(macOS)
import AppKit
import Testing
@testable import PercolatorUI

/// #885: pinned to the bottom, toggling a row's expansion animates its height and the view glides to the new bottom
/// with it (frames stepped on a manual clock): it never jumps there first, and a collapse is never clamped.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptHeightGlideTests {
    typealias Probe = TranscriptRenderTests.Probe
    typealias Model = TranscriptRenderTests.Model

    static func pinnedProbe(textMotion: Bool = true) async throws -> (Probe, ManualClock) {
        let model = Model(TranscriptTableBehaviourTests.rows(), hasMore: false)
        model.textMotion = textMotion
        let probe = await Probe(model)
        let coordinator = try #require(probe.coordinator)
        coordinator.reduceMotionOverride = false
        let clock = ManualClock()
        coordinator.followClock = clock
        try #require(coordinator.scroller.pin.isPinned)
        return (probe, clock)
    }

    /// Toggles `id` and runs its height pass now (no run-loop turn: the rows' animation can't end before the frames).
    static func toggle(_ coordinator: TranscriptTableCoordinator, _ id: String) {
        coordinator.rowState.toggle(id, default: false)
        coordinator.runHeightPass()
    }

    static func finish(_ coordinator: TranscriptTableCoordinator, _ clock: ManualClock) {
        clock.advance(by: .seconds(Motion.toggleDuration) + .milliseconds(10))
        coordinator.stepGlide()
    }

    @Test func expandingAndCollapsingWhilePinnedGlidesWithTheRowsAndEndsAtTheBottom() async throws {
        let (probe, clock) = try await Self.pinnedProbe()
        let coordinator = try #require(probe.coordinator)
        let tool = try #require(TranscriptTableBehaviourTests.visibleToolRow(probe), "no tool row in view")
        for expand in [true, false] {
            let before = coordinator.visibleTop
            let oldBottom = coordinator.realBottomOffset
            Self.toggle(coordinator, tool.id)
            #expect(coordinator.heightGlide.isGliding, "expand \(expand): no glide \(coordinator.counters)")
            #expect(abs(coordinator.visibleTop - before) < 0.5, "expand \(expand): jumped from \(before) to \(coordinator.visibleTop)")
            #expect(coordinator.scroller.pin.isPinned)
            // Telling the spacer its height mustn't cut the rows' animation short.
            let table = try #require(probe.table)
            let sliding = sampleWhileSpinning(window: 0.05) {
                guard let below = table.rowView(atRow: tool.row + 1, makeIfNecessary: false) else { return false }
                return abs(below.frame.minY - table.rect(ofRow: tool.row + 1).minY) >= 1 || !(below.layer?.animationKeys() ?? []).isEmpty
            }
            #expect(sliding, "expand \(expand): the row below jumped to its place")
            let newBottom = coordinator.realBottomOffset
            #expect(expand ? newBottom > oldBottom + 100 : newBottom < oldBottom - 100)
            if !expand { #expect(coordinator.glideExtra > 100, "a collapse keeps its start reachable") }
            clock.advance(by: .seconds(Motion.toggleDuration / 2))
            coordinator.stepGlide()
            let mid = coordinator.visibleTop
            #expect(expand ? mid > before && mid < newBottom : mid < before && mid > newBottom, "expand \(expand): mid \(mid)")
            #expect(coordinator.scroller.pin.isPinned)
            Self.finish(coordinator, clock)
            #expect(!coordinator.heightGlide.isGliding)
            #expect(coordinator.glideExtra == 0)
            #expect(abs(coordinator.visibleTop - coordinator.bottomOffset) < 0.5)
            #expect(coordinator.scroller.pin.isPinned)
        }
    }

    @Test func scrollingAwayMidGlideStopsItUnpinned() async throws {
        let (probe, clock) = try await Self.pinnedProbe()
        let coordinator = try #require(probe.coordinator)
        let tool = try #require(TranscriptTableBehaviourTests.visibleToolRow(probe))
        Self.toggle(coordinator, tool.id)
        clock.advance(by: .seconds(Motion.toggleDuration / 2))
        coordinator.stepGlide()
        await probe.scroll(to: 200)
        #expect(!coordinator.heightGlide.isGliding)
        #expect(!coordinator.scroller.pin.isPinned)
        #expect(coordinator.glideExtra == 0)
    }

    @Test func anEarlierAnimationEndingLeavesANewerGlideRunning() async throws {
        let (probe, clock) = try await Self.pinnedProbe()
        let coordinator = try #require(probe.coordinator)
        let tool = try #require(TranscriptTableBehaviourTests.visibleToolRow(probe))
        Self.toggle(coordinator, tool.id)
        clock.advance(by: .milliseconds(100))
        coordinator.stepGlide()
        Self.toggle(coordinator, tool.id)
        let restarted = coordinator.visibleTop
        // The first toggle's rows finish while the second's glide runs.
        coordinator.heightAnimationEnded(startedIn: coordinator.agentEpoch)
        #expect(coordinator.heightGlide.isGliding)
        #expect(abs(coordinator.visibleTop - restarted) < 0.5)
        Self.finish(coordinator, clock)
        #expect(abs(coordinator.visibleTop - coordinator.bottomOffset) < 0.5)
    }

    @Test func scrollingDownMidGlideStaysPinned() async throws {
        let (probe, clock) = try await Self.pinnedProbe()
        let coordinator = try #require(probe.coordinator)
        let tool = try #require(TranscriptTableBehaviourTests.visibleToolRow(probe))
        Self.toggle(coordinator, tool.id)
        clock.advance(by: .seconds(Motion.toggleDuration / 4))
        coordinator.stepGlide()
        await probe.scroll(to: coordinator.visibleTop + 20)
        #expect(coordinator.scroller.pin.isPinned)
    }

    @Test func withoutTextMotionTheViewSnapsToTheBottomAsBefore() async throws {
        let (probe, _) = try await Self.pinnedProbe(textMotion: false)
        let coordinator = try #require(probe.coordinator)
        let tool = try #require(TranscriptTableBehaviourTests.visibleToolRow(probe))
        Self.toggle(coordinator, tool.id)
        #expect(!coordinator.heightGlide.isGliding)
        #expect(abs(coordinator.visibleTop - coordinator.bottomOffset) < 0.5)
    }
}
#endif
