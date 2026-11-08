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
