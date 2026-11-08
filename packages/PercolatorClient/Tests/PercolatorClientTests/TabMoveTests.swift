import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct TabMoveTests {
    static let host = HostID(rawValue: "h")
    static let t1 = Surface.terminal(TerminalID(host: host, local: "1"))
    static let t2 = Surface.terminal(TerminalID(host: host, local: "2"))
    static let t3 = Surface.terminal(TerminalID(host: host, local: "3"))
    static let t4 = Surface.terminal(TerminalID(host: host, local: "4"))

    static func layout(
        main: [Surface] = [], bottom: [Surface] = [], side: [Surface] = [], bottomCollapsed: Bool = false, sideCollapsed: Bool = false
    ) -> SessionLayout {
        SessionLayout(main: main, bottom: bottom, side: side, bottomCollapsed: bottomCollapsed, sideCollapsed: sideCollapsed)
    }

    @Test func crossRegionBeforeASurfaceInsertsAtItsIndex() {
        let l = Self.layout(main: [Self.t1], bottom: [Self.t2, Self.t3])
        let ops = TabMove.ops(moving: Self.t1, to: .bottom, before: Self.t3, in: l, pinned: nil)
        #expect(ops == [.moveTab(Self.t1, to: .bottom, at: 1)])
    }

    @Test func crossRegionToEndUsesTargetCount() {
        let l = Self.layout(main: [Self.t1], bottom: [Self.t2, Self.t3])
        let ops = TabMove.ops(moving: Self.t1, to: .bottom, before: nil, in: l, pinned: nil)
        #expect(ops == [.moveTab(Self.t1, to: .bottom, at: 2)])
    }

    @Test func collapsedBottomAndSideAppendSetCollapsedAfterTheMove() {
        let l = Self.layout(main: [Self.t1], bottomCollapsed: true, sideCollapsed: true)
        #expect(TabMove.ops(moving: Self.t1, to: .bottom, before: nil, in: l, pinned: nil)
            == [.moveTab(Self.t1, to: .bottom, at: 0), .setCollapsed(.bottom, false)])
        #expect(TabMove.ops(moving: Self.t1, to: .side, before: nil, in: l, pinned: nil)
            == [.moveTab(Self.t1, to: .side, at: 0), .setCollapsed(.side, false)])
    }

    @Test func mainTargetNeverCollapsesAndVisibleRegionAddsNone() {
        let l = Self.layout(main: [Self.t1], bottom: [Self.t2], side: [Self.t3], bottomCollapsed: true, sideCollapsed: false)
        #expect(TabMove.ops(moving: Self.t2, to: .main, before: nil, in: l, pinned: nil) == [.moveTab(Self.t2, to: .main, at: 1)])
        #expect(TabMove.ops(moving: Self.t1, to: .side, before: nil, in: l, pinned: nil) == [.moveTab(Self.t1, to: .side, at: 1)])
    }

    @Test func sameRegionDelegatesToTabReorder() {
        let l = Self.layout(bottom: [Self.t1, Self.t2, Self.t3])
        let ops = TabMove.ops(moving: Self.t3, to: .bottom, before: Self.t1, in: l, pinned: nil)
        let expected = TabReorder.ops(moving: [Self.t3.id], before: Self.t1.id, in: .bottom, surfaces: l.bottom)
        #expect(ops == expected)
        #expect(!ops.isEmpty)
    }

    @Test func sameRegionBeforePinnedHomeFloorsAtOne() {
        let l = Self.layout(main: [.home, Self.t1, Self.t2])
        let ops = TabMove.ops(moving: Self.t2, to: .main, before: .home, in: l, pinned: .home)
        let expected = TabReorder.ops(moving: [Self.t2.id], before: Surface.home.id, in: .main, surfaces: l.main, pinned: .home)
        #expect(ops == expected)
        #expect(ops == [.moveTab(Self.t2, to: .main, at: 1)])
    }

    @Test func collapsedTargetWithBeforeInsertsAtItsIndexThenExpands() {
        let l = Self.layout(main: [Self.t1], bottom: [Self.t2, Self.t3], bottomCollapsed: true)
        let ops = TabMove.ops(moving: Self.t1, to: .bottom, before: Self.t3, in: l, pinned: nil)
        #expect(ops == [.moveTab(Self.t1, to: .bottom, at: 1), .setCollapsed(.bottom, false)])
    }

    @Test func sameRegionNoOpIsEmpty() {
        let l = Self.layout(bottom: [Self.t1, Self.t2, Self.t3])
        #expect(TabMove.ops(moving: Self.t3, to: .bottom, before: nil, in: l, pinned: nil).isEmpty)
        #expect(TabMove.ops(moving: Self.t1, to: .bottom, before: Self.t2, in: l, pinned: nil).isEmpty)
    }

    @Test func unknownSurfaceIsEmpty() {
        let l = Self.layout(main: [Self.t1])
        #expect(TabMove.ops(moving: Self.t4, to: .bottom, before: nil, in: l, pinned: nil).isEmpty)
    }

    @Test func pinnedSurfaceNeverMoves() {
        let l = Self.layout(main: [.home, Self.t1])
        #expect(TabMove.ops(moving: .home, to: .bottom, before: nil, in: l, pinned: .home).isEmpty)
    }

    @Test func dropBeforePinnedHomeLandsAfterIt() {
        let l = Self.layout(main: [.home, Self.t1], bottom: [Self.t2, Self.t3])
        let ops = TabMove.ops(moving: Self.t2, to: .main, before: .home, in: l, pinned: .home)
        #expect(ops == [.moveTab(Self.t2, to: .main, at: 1)])
    }

    @Test func beforeNotInTargetRegionAppends() {
        let l = Self.layout(main: [Self.t1], bottom: [Self.t2], side: [Self.t3])
        let ops = TabMove.ops(moving: Self.t1, to: .bottom, before: Self.t3, in: l, pinned: nil)
        #expect(ops == [.moveTab(Self.t1, to: .bottom, at: 1)])
    }

    @Test func beforeSelfIsEmpty() {
        let l = Self.layout(main: [Self.t1], bottom: [Self.t2])
        #expect(TabMove.ops(moving: Self.t1, to: .bottom, before: Self.t1, in: l, pinned: nil).isEmpty)
    }

    // MARK: Emptied source collapses

    @Test func theLastTabOutOfTheSideCollapsesItAfterTheMove() {
        let l = Self.layout(main: [Self.t1], side: [Self.t2])
        #expect(TabMove.ops(moving: Self.t2, to: .main, before: nil, in: l, pinned: nil)
            == [.moveTab(Self.t2, to: .main, at: 1), .setCollapsed(.side, true)])
    }

    @Test func theLastTabOutOfTheBottomCollapsesItAfterTheMove() {
        let l = Self.layout(main: [Self.t1], bottom: [Self.t2], side: [Self.t3])
        #expect(TabMove.ops(moving: Self.t2, to: .side, before: Self.t3, in: l, pinned: nil)
            == [.moveTab(Self.t2, to: .side, at: 0), .setCollapsed(.bottom, true)])
    }

    @Test func aSourceWithOtherTabsStaysOpen() {
        let l = Self.layout(main: [Self.t1], side: [Self.t2, Self.t3])
        #expect(TabMove.ops(moving: Self.t2, to: .main, before: nil, in: l, pinned: nil) == [.moveTab(Self.t2, to: .main, at: 1)])
    }

    @Test func aSameRegionMoveNeverCollapses() {
        let l = Self.layout(side: [Self.t1, Self.t2])
        let ops = TabMove.ops(moving: Self.t2, to: .side, before: Self.t1, in: l, pinned: nil)
        #expect(!ops.isEmpty)
        #expect(!ops.contains { if case .setCollapsed = $0 { true } else { false } })
        // The only tab "moved" onto its own region is a no-op, nothing collapses.
        #expect(TabMove.ops(moving: Self.t1, to: .side, before: nil, in: Self.layout(side: [Self.t1]), pinned: nil).isEmpty)
    }

    @Test func mainNeverCollapses() {
        let l = Self.layout(main: [Self.t1], bottom: [Self.t2])
        #expect(TabMove.ops(moving: Self.t1, to: .bottom, before: nil, in: l, pinned: nil) == [.moveTab(Self.t1, to: .bottom, at: 1)])
    }

    @Test func aCollapsedTargetOpensThenTheEmptiedSourceCollapses() {
        let l = Self.layout(main: [Self.t1], bottom: [Self.t2], side: [Self.t3], bottomCollapsed: true)
        #expect(TabMove.ops(moving: Self.t3, to: .bottom, before: nil, in: l, pinned: nil)
            == [.moveTab(Self.t3, to: .bottom, at: 1), .setCollapsed(.bottom, false), .setCollapsed(.side, true)])
    }
}

@Suite(.timeLimit(.minutes(1))) struct TabCloseTests {
    static let t1 = TabMoveTests.t1
    static let t2 = TabMoveTests.t2
    static let t3 = TabMoveTests.t3

    @Test func closingTheLastSideTabCollapsesTheSide() {
        let l = TabMoveTests.layout(main: [Self.t1], side: [Self.t2])
        #expect(TabClose.ops(closing: Self.t2, in: l) == [.closeTab(Self.t2), .setCollapsed(.side, true)])
        #expect(TabClose.emptiedRegion(removing: Self.t2, from: l) == .side)
    }

    @Test func closingTheLastBottomTabCollapsesTheBottom() {
        let l = TabMoveTests.layout(main: [Self.t1], bottom: [Self.t2])
        #expect(TabClose.ops(closing: Self.t2, in: l) == [.closeTab(Self.t2), .setCollapsed(.bottom, true)])
    }

    @Test func closingATabWithSiblingsOnlyCloses() {
        let l = TabMoveTests.layout(main: [Self.t1], bottom: [Self.t2, Self.t3])
        #expect(TabClose.ops(closing: Self.t2, in: l) == [.closeTab(Self.t2)])
        #expect(TabClose.emptiedRegion(removing: Self.t2, from: l) == nil)
    }

    @Test func closingTheLastMainTabNeverCollapses() {
        let l = TabMoveTests.layout(main: [Self.t1], bottom: [Self.t2])
        #expect(TabClose.ops(closing: Self.t1, in: l) == [.closeTab(Self.t1)])
        #expect(TabClose.emptiedRegion(removing: Self.t1, from: l) == nil)
    }

    @Test func closingATabNotInTheLayoutSendsNothing() {
        let l = TabMoveTests.layout(main: [Self.t1])
        #expect(TabClose.ops(closing: Self.t2, in: l).isEmpty)
        #expect(TabClose.emptiedRegion(removing: Self.t2, from: l) == nil)
    }
}
