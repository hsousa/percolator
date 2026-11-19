import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct SidePanelWidthTests {
    @Test func widthIsTheSessionsFractionOfTheWorkspace() {
        #expect(SidePanelWidth.width(fraction: 0.3, total: 1000) == 300)
        #expect(SidePanelWidth.width(fraction: 0.5, total: 3000) == 1500)
    }

    @Test func widthKeepsThePanelsMinimumAndLeavesRoomForMain() {
        #expect(SidePanelWidth.width(fraction: 0.1, total: 1000) == SidePanelWidth.minimum) // 100 -> 220
        #expect(SidePanelWidth.width(fraction: 0.8, total: 1000) == 680) // 800, minus room for main
        #expect(SidePanelWidth.width(fraction: 0.8, total: 400) == SidePanelWidth.minimum) // both can't fit: panel's wins
    }

    /// #820: the default panel is half the workspace and keeps that share as the window resizes, within the clamps.
    @Test func theDefaultPanelIsHalfTheWorkspaceWithinTheClamps() {
        let half = SessionLayout.defaultSideFraction
        #expect(SidePanelWidth.width(fraction: half, total: 1000) == 500)
        #expect(SidePanelWidth.width(fraction: half, total: 2400) == 1200)
        #expect(SidePanelWidth.width(fraction: half, total: 600) == 280) // main keeps its 320
        #expect(SidePanelWidth.width(fraction: half, total: 400) == SidePanelWidth.minimum) // both can't fit: panel's wins
    }

    /// #820: a drag ending within `snapDistance` points of the half-way divider position lands exactly on the default.
    @Test func aDragNearHalfSnapsToTheDefault() {
        let half = SessionLayout.defaultSideFraction
        #expect(SidePanelWidth.snapped(0.5, total: 1000) == half)
        #expect(SidePanelWidth.snapped(0.507, total: 1000) == half) // 7 points off
        #expect(SidePanelWidth.snapped(0.493, total: 1000) == half)
        #expect(SidePanelWidth.snapped(0.51, total: 1000) == 0.51) // 10 points off: left alone
        #expect(SidePanelWidth.snapped(0.3, total: 1000) == 0.3)
        #expect(SidePanelWidth.snapped(0.503, total: 3000) == 0.503) // 9 points off on a wide window
        #expect(SidePanelWidth.snapped(0.49, total: 0) == 0.49) // unknown width: no snap
    }

    @Test func unknownWorkspaceWidthGivesTheMinimum() {
        #expect(SidePanelWidth.width(fraction: 0.3, total: 0) == SidePanelWidth.minimum)
        #expect(SidePanelWidth.width(fraction: 0.3, total: .nan) == SidePanelWidth.minimum)
    }

    @Test func dragPositionBecomesTheShareRightOfItClampedToTheDaemonsRange() {
        #expect(SidePanelWidth.fraction(forDragX: 750, total: 1000) == 0.25)
        #expect(SidePanelWidth.fraction(forDragX: 990, total: 1000) == SessionLayout.fractionRange.lowerBound)
        #expect(SidePanelWidth.fraction(forDragX: 10, total: 1000) == SessionLayout.fractionRange.upperBound)
        #expect(SidePanelWidth.fraction(forDragX: 10, total: 0) == SessionLayout.defaultSideFraction)
    }
}
