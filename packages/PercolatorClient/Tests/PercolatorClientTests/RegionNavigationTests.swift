import CoreGraphics
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #1502: where ⌃⌘ + arrow moves keyboard focus, and which region a view or a click belongs to.
@Suite(.timeLimit(.minutes(1))) struct RegionNavigationTests {
    static let layout = SessionLayout(main: [.settings], bottom: [.diff], side: [.files], bottomCollapsed: false, sideCollapsed: false)

    @Test(arguments: [
        (LayoutRegion.main, RegionDirection.right, LayoutRegion?.some(.side)), (.main, .down, .bottom), (.main, .left, nil), (.main, .up, nil),
        (.side, .left, .main), (.side, .right, nil), (.side, .up, nil), (.side, .down, nil),
        (.bottom, .up, .main), (.bottom, .right, .side), (.bottom, .left, nil), (.bottom, .down, nil),
    ])
    func anArrowGoesToTheRegionOnThatSide(from: LayoutRegion, direction: RegionDirection, to: LayoutRegion?) {
        #expect(RegionNavigation.neighbour(of: from, direction, in: Self.layout) == to)
    }

    @Test func aHiddenRegionIsNoTarget() {
        var layout = Self.layout
        layout.sideCollapsed = true
        #expect(RegionNavigation.neighbour(of: .main, .right, in: layout) == nil)
        #expect(RegionNavigation.neighbour(of: .main, .down, in: layout) == .bottom)
        layout.bottomCollapsed = true
        #expect(RegionNavigation.neighbour(of: .main, .down, in: layout) == nil)
    }

    @Test func aRegionWithoutTabsIsNoTarget() {
        var layout = Self.layout
        layout.side = []
        #expect(RegionNavigation.neighbour(of: .main, .right, in: layout) == nil)
    }

    static let cards: [LayoutRegion: CGRect] = [
        .main: CGRect(x: 0, y: 0, width: 600, height: 400), .bottom: CGRect(x: 0, y: 406, width: 600, height: 194),
        .side: CGRect(x: 606, y: 0, width: 294, height: 600),
    ]

    @Test func aPointBelongsToTheCardUnderItAndAGutterToNone() {
        #expect(RegionNavigation.region(at: CGPoint(x: 10, y: 10), in: Self.cards) == .main)
        #expect(RegionNavigation.region(at: CGPoint(x: 10, y: 500), in: Self.cards) == .bottom)
        #expect(RegionNavigation.region(at: CGPoint(x: 700, y: 500), in: Self.cards) == .side)
        #expect(RegionNavigation.region(at: CGPoint(x: 603, y: 100), in: Self.cards) == nil)
        #expect(RegionNavigation.region(at: CGPoint(x: 100, y: 403), in: Self.cards) == nil)
        #expect(RegionNavigation.region(at: CGPoint(x: -40, y: 100), in: Self.cards) == nil, "the sidebar")
    }

    @Test func aViewBelongsToTheCardHoldingAllOfIt() {
        #expect(RegionNavigation.region(holding: CGRect(x: 606, y: 32, width: 294, height: 568.5), in: Self.cards) == .side, "rounding")
        #expect(RegionNavigation.region(holding: CGRect(x: 20, y: 420, width: 100, height: 20), in: Self.cards) == .bottom)
        #expect(RegionNavigation.region(holding: CGRect(x: 0, y: 0, width: 900, height: 600), in: Self.cards) == nil, "the window's content")
        #expect(RegionNavigation.region(holding: .zero, in: Self.cards) == nil, "scrolled out of sight")
    }
}
