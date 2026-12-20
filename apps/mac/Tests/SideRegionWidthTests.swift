import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct SideRegionWidthTests {
    @Test func widthIsTheSessionsFractionOfTheWorkspace() {
        #expect(SideRegionWidth.width(fraction: 0.3, total: 1000) == 300)
        #expect(SideRegionWidth.width(fraction: 0.5, total: 3000) == 1500)
    }

    @Test func widthKeepsThePanelsMinimumAndLeavesRoomForMain() {
        #expect(SideRegionWidth.width(fraction: 0.1, total: 1000) == SideRegionWidth.minimum) // 100 -> 220
        #expect(SideRegionWidth.width(fraction: 0.8, total: 1000) == 680) // 800, minus room for main
        #expect(SideRegionWidth.width(fraction: 0.8, total: 400) == SideRegionWidth.minimum) // both can't fit: panel's wins
    }

    /// #820: the default panel is half the workspace and keeps that share as the window resizes, within the clamps.
    @Test func theDefaultPanelIsHalfTheWorkspaceWithinTheClamps() {
        let half = SessionLayout.defaultSideFraction
        #expect(SideRegionWidth.width(fraction: half, total: 1000) == 500)
        #expect(SideRegionWidth.width(fraction: half, total: 2400) == 1200)
        #expect(SideRegionWidth.width(fraction: half, total: 600) == 280) // main keeps its 320
        #expect(SideRegionWidth.width(fraction: half, total: 400) == SideRegionWidth.minimum) // both can't fit: panel's wins
    }

    /// #820: a drag ending within `snapDistance` points of the half-way divider position lands exactly on the default.
    @Test func aDragNearHalfSnapsToTheDefault() {
        let half = SessionLayout.defaultSideFraction
        #expect(SideRegionWidth.snapped(0.5, total: 1000) == half)
        #expect(SideRegionWidth.snapped(0.507, total: 1000) == half) // 7 points off
        #expect(SideRegionWidth.snapped(0.493, total: 1000) == half)
        #expect(SideRegionWidth.snapped(0.51, total: 1000) == 0.51) // 10 points off: left alone
        #expect(SideRegionWidth.snapped(0.3, total: 1000) == 0.3)
        #expect(SideRegionWidth.snapped(0.503, total: 3000) == 0.503) // 9 points off on a wide window
        #expect(SideRegionWidth.snapped(0.49, total: 0) == 0.49) // unknown width: no snap
    }

    @Test func unknownWorkspaceWidthGivesTheMinimum() {
        #expect(SideRegionWidth.width(fraction: 0.3, total: 0) == SideRegionWidth.minimum)
        #expect(SideRegionWidth.width(fraction: 0.3, total: .nan) == SideRegionWidth.minimum)
    }

    @Test func dragPositionBecomesTheShareRightOfItClampedToTheDaemonsRange() {
        #expect(SideRegionWidth.fraction(forDragX: 750, total: 1000) == 0.25)
        #expect(SideRegionWidth.fraction(forDragX: 990, total: 1000) == SessionLayout.fractionRange.lowerBound)
        #expect(SideRegionWidth.fraction(forDragX: 10, total: 1000) == SessionLayout.fractionRange.upperBound)
        #expect(SideRegionWidth.fraction(forDragX: 10, total: 0) == SessionLayout.defaultSideFraction)
    }
}
