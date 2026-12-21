import CoreGraphics
import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct TabDropZoneTests {
    static let container = CGRect(x: 0, y: 0, width: 1000, height: 800)
    static let resultSide = CGRect(x: 700, y: 40, width: 300, height: 760)
    static let resultBottom = CGRect(x: 0, y: 560, width: 700, height: 240)
    static let sideToggle = CGRect(x: 960, y: 8, width: 24, height: 24)
    static let bottomToggle = CGRect(x: 920, y: 8, width: 24, height: 24)

    static func geo(bottomVisible: Bool, sideVisible: Bool) -> TabDropGeometry {
        let mainWidth: CGFloat = sideVisible ? 700 : 1000
        let mainHeight: CGFloat = bottomVisible ? 520 : 760
        return TabDropGeometry(
            main: CGRect(x: 0, y: 40, width: mainWidth, height: mainHeight),
            bottom: bottomVisible ? CGRect(x: 0, y: 560, width: mainWidth, height: 240) : nil,
            side: sideVisible ? resultSide : nil,
            resultBottom: resultBottom, resultSide: resultSide, stripHeight: 30,
            bottomToggle: bottomVisible ? nil : bottomToggle, sideToggle: sideVisible ? nil : sideToggle, container: container)
    }

    @Test func toggleBeatsEverythingElse() {
        // Both regions collapsed; the toggles are placed over main's tab bar and the collapsed regions' areas.
        let g = TabDropGeometry(
            main: CGRect(x: 0, y: 40, width: 1000, height: 760), bottom: nil, side: nil,
            resultBottom: Self.resultBottom, resultSide: Self.resultSide, stripHeight: 30,
            bottomToggle: CGRect(x: 400, y: 760, width: 24, height: 24), sideToggle: CGRect(x: 950, y: 45, width: 24, height: 24),
            container: Self.container)
        // Side toggle overlaps main's tab bar (y 40..<70) and the side area (x >= 700).
        let sidePoint = CGPoint(x: 960, y: 50)
        #expect(g.main.contains(sidePoint) && TabDropZone.areaRect(for: .side, in: g)?.contains(sidePoint) == true)
        #expect(TabDropZone.target(at: sidePoint, in: g) == .toggle(.side))
        // Bottom toggle overlaps the bottom area (y >= 560) and main's body.
        let bottomPoint = CGPoint(x: 410, y: 770)
        #expect(TabDropZone.areaRect(for: .bottom, in: g)?.contains(bottomPoint) == true)
        #expect(TabDropZone.target(at: bottomPoint, in: g) == .toggle(.bottom))
        // Just outside the toggle the tab bar/area win again.
        #expect(TabDropZone.target(at: CGPoint(x: 940, y: 50), in: g) == .tabBar(.main))
        #expect(TabDropZone.target(at: CGPoint(x: 410, y: 790), in: g) == .area(.bottom))
    }

    @Test func exactAreaEdges() {
        let g = Self.geo(bottomVisible: false, sideVisible: false)
        #expect(TabDropZone.target(at: CGPoint(x: 1000, y: 400), in: g) == nil)
        #expect(TabDropZone.target(at: CGPoint(x: 500, y: 800), in: g) == nil)
        #expect(TabDropZone.target(at: CGPoint(x: 1000, y: 800), in: g) == nil)
        // The bottom area hands off to the side area at the side's would-be leading edge (x 700).
        #expect(TabDropZone.target(at: CGPoint(x: 700, y: 750), in: g) == .area(.side))
        #expect(TabDropZone.target(at: CGPoint(x: 699, y: 750), in: g) == .area(.bottom))
        #expect(TabDropZone.target(at: CGPoint(x: 999, y: 799), in: g) == .area(.side))
        // The bottom area starts at its would-be top edge (y 560).
        #expect(TabDropZone.target(at: CGPoint(x: 400, y: 559), in: g) == .body(.main))
        #expect(TabDropZone.target(at: CGPoint(x: 400, y: 560), in: g) == .area(.bottom))
        #expect(TabDropZone.target(at: CGPoint(x: 699, y: 400), in: g) == .body(.main))
    }

    /// The cards stand apart (#1501): a drop on the gutter beside the side card still lands, at every height.
    @Test func theGutterBesideTheSideTakesDropsForIt() {
        let g = TabDropGeometry(
            main: CGRect(x: 0, y: 40, width: 694, height: 520), bottom: CGRect(x: 0, y: 566, width: 694, height: 234),
            side: Self.resultSide, resultBottom: Self.resultBottom, resultSide: Self.resultSide, stripHeight: 30,
            bottomToggle: nil, sideToggle: nil, container: Self.container)
        for y in [50.0, 300, 700] {
            #expect(TabDropZone.target(at: CGPoint(x: 694, y: y), in: g) == .body(.side))
            #expect(TabDropZone.target(at: CGPoint(x: 699.5, y: y), in: g) == .body(.side))
        }
        #expect(TabDropZone.target(at: CGPoint(x: 693, y: 300), in: g) == .body(.main))
    }

    @Test func stripHeightIsClampedToShortRegion() {
        // Bottom is 20pt tall (< stripHeight 30) and overlapped by main: points below it are not its tab bar.
        let g = TabDropGeometry(
            main: CGRect(x: 0, y: 40, width: 1000, height: 720), bottom: CGRect(x: 0, y: 500, width: 1000, height: 20), side: nil,
            resultBottom: Self.resultBottom, resultSide: Self.resultSide, stripHeight: 30,
            bottomToggle: nil, sideToggle: nil, container: Self.container)
        #expect(TabDropZone.target(at: CGPoint(x: 100, y: 510), in: g) == .tabBar(.bottom))
        #expect(TabDropZone.target(at: CGPoint(x: 100, y: 525), in: g) == .body(.main))
    }

    @Test func resultRectForVisibleSideIsItsCurrentRect() {
        let side = CGRect(x: 750, y: 40, width: 250, height: 760)
        let g = TabDropGeometry(
            main: CGRect(x: 0, y: 40, width: 750, height: 760), bottom: nil, side: side,
            resultBottom: Self.resultBottom, resultSide: Self.resultSide, stripHeight: 30,
            bottomToggle: Self.bottomToggle, sideToggle: nil, container: Self.container)
        #expect(TabDropZone.resultRect(for: .side, in: g) == side)
        #expect(TabDropZone.resultRect(for: .bottom, in: g) == Self.resultBottom)
    }

    @Test func stripBeatsArea() {
        let g = Self.geo(bottomVisible: false, sideVisible: false)
        // main tab bar spans y 40..<70; the trailing x range is also the side area.
        #expect(TabDropZone.target(at: CGPoint(x: 950, y: 50), in: g) == .tabBar(.main))
    }

    @Test func areaBeatsBody() {
        let g = Self.geo(bottomVisible: false, sideVisible: false)
        #expect(TabDropZone.target(at: CGPoint(x: 950, y: 400), in: g) == .area(.side))
        // The whole would-be side, not just an edge band.
        #expect(TabDropZone.target(at: CGPoint(x: 710, y: 100), in: g) == .area(.side))
        #expect(TabDropZone.target(at: CGPoint(x: 400, y: 750), in: g) == .area(.bottom))
        #expect(TabDropZone.target(at: CGPoint(x: 10, y: 570), in: g) == .area(.bottom))
        #expect(TabDropZone.target(at: CGPoint(x: 400, y: 400), in: g) == .body(.main))
    }

    @Test func sharedCornerBelongsToSideWhenBothCollapsed() {
        let g = Self.geo(bottomVisible: false, sideVisible: false)
        #expect(TabDropZone.target(at: CGPoint(x: 980, y: 780), in: g) == .area(.side))
        #expect(TabDropZone.target(at: CGPoint(x: 701, y: 561), in: g) == .area(.side))
    }

    /// The app's would-be bottom spans the main column, which is the whole row while the side is collapsed: its area
    /// then stops at the side's would-be rect (the side owns the corner); with the side shown it is the column alone.
    @Test func bottomAreaExcludesSideAreaOnlyWhenSideCollapsed() {
        let fullWidthBottom = CGRect(x: 0, y: 560, width: 1000, height: 240)
        let both = TabDropGeometry(
            main: CGRect(x: 0, y: 40, width: 1000, height: 760), bottom: nil, side: nil,
            resultBottom: fullWidthBottom, resultSide: Self.resultSide, stripHeight: 30,
            bottomToggle: nil, sideToggle: nil, container: Self.container)
        #expect(TabDropZone.areaRect(for: .bottom, in: both) == CGRect(x: 0, y: 560, width: 700, height: 240))
        #expect(TabDropZone.target(at: CGPoint(x: 699, y: 750), in: both) == .area(.bottom))
        #expect(TabDropZone.target(at: CGPoint(x: 850, y: 750), in: both) == .area(.side))
        // Tint over the bottom area still shows the full would-be bottom.
        #expect(TabDropZone.resultRect(for: .bottom, in: both) == fullWidthBottom)
        let sideOpen = Self.geo(bottomVisible: false, sideVisible: true)
        #expect(TabDropZone.areaRect(for: .bottom, in: sideOpen) == Self.resultBottom)
    }

    @Test func sideVisibleBottomCollapsed() {
        let g = Self.geo(bottomVisible: false, sideVisible: true)
        #expect(TabDropZone.areaRect(for: .side, in: g) == nil)
        #expect(TabDropZone.target(at: CGPoint(x: 400, y: 700), in: g) == .area(.bottom))
        #expect(TabDropZone.target(at: CGPoint(x: 400, y: 300), in: g) == .body(.main))
        // Under the shown side the side's own tab bar/body win, never the bottom area.
        #expect(TabDropZone.target(at: CGPoint(x: 850, y: 750), in: g) == .body(.side))
        #expect(TabDropZone.target(at: CGPoint(x: 850, y: 50), in: g) == .tabBar(.side))
    }

    @Test func sideAreaIsTheWouldBeSide() {
        let g = Self.geo(bottomVisible: true, sideVisible: false)
        #expect(TabDropZone.areaRect(for: .side, in: g) == Self.resultSide)
        #expect(TabDropZone.target(at: CGPoint(x: 950, y: 100), in: g) == .area(.side))
        // Over the shown bottom's body the side area wins; its tab bar still beats the area.
        #expect(TabDropZone.target(at: CGPoint(x: 950, y: 790), in: g) == .area(.side))
        #expect(TabDropZone.target(at: CGPoint(x: 950, y: 570), in: g) == .tabBar(.bottom))
        #expect(TabDropZone.target(at: CGPoint(x: 600, y: 700), in: g) == .body(.bottom))
    }

    /// A short window: the would-be bottom (min height) reaches up over main's tab bar, which still wins.
    @Test func mainStripBeatsTheBottomArea() {
        let g = TabDropGeometry(
            main: CGRect(x: 0, y: 40, width: 1000, height: 80), bottom: nil, side: CGRect(x: 700, y: 40, width: 300, height: 80),
            resultBottom: CGRect(x: 0, y: 40, width: 700, height: 80), resultSide: Self.resultSide, stripHeight: 30,
            bottomToggle: nil, sideToggle: nil, container: CGRect(x: 0, y: 0, width: 1000, height: 120))
        #expect(TabDropZone.target(at: CGPoint(x: 100, y: 50), in: g) == .tabBar(.main))
        #expect(TabDropZone.target(at: CGPoint(x: 100, y: 69), in: g) == .tabBar(.main))
        #expect(TabDropZone.target(at: CGPoint(x: 100, y: 70), in: g) == .area(.bottom))
    }

    /// The narrowest window (`SideRegionWidth`: side 220, main 320): both areas still split the width without overlap.
    @Test func narrowWindow() {
        let container = CGRect(x: 0, y: 0, width: 540, height: 600)
        let g = TabDropGeometry(
            main: CGRect(x: 0, y: 40, width: 540, height: 560), bottom: nil, side: nil,
            resultBottom: CGRect(x: 0, y: 440, width: 540, height: 160), resultSide: CGRect(x: 320, y: 40, width: 220, height: 560),
            stripHeight: 30, bottomToggle: nil, sideToggle: nil, container: container)
        #expect(TabDropZone.areaRect(for: .bottom, in: g) == CGRect(x: 0, y: 440, width: 320, height: 160))
        #expect(TabDropZone.target(at: CGPoint(x: 319, y: 500), in: g) == .area(.bottom))
        #expect(TabDropZone.target(at: CGPoint(x: 320, y: 500), in: g) == .area(.side))
        #expect(TabDropZone.target(at: CGPoint(x: 330, y: 200), in: g) == .area(.side))
        #expect(TabDropZone.target(at: CGPoint(x: 100, y: 200), in: g) == .body(.main))
        #expect(TabDropZone.target(at: CGPoint(x: 500, y: 50), in: g) == .tabBar(.main))
    }

    @Test func visibleStripsAndBodies() {
        let g = Self.geo(bottomVisible: true, sideVisible: true)
        #expect(TabDropZone.target(at: CGPoint(x: 100, y: 55), in: g) == .tabBar(.main))
        #expect(TabDropZone.target(at: CGPoint(x: 100, y: 575), in: g) == .tabBar(.bottom))
        #expect(TabDropZone.target(at: CGPoint(x: 800, y: 55), in: g) == .tabBar(.side))
        #expect(TabDropZone.target(at: CGPoint(x: 100, y: 300), in: g) == .body(.main))
        #expect(TabDropZone.target(at: CGPoint(x: 100, y: 700), in: g) == .body(.bottom))
        #expect(TabDropZone.target(at: CGPoint(x: 800, y: 400), in: g) == .body(.side))
    }

    @Test func stripHeightBoundary() {
        let g = Self.geo(bottomVisible: true, sideVisible: true)
        #expect(TabDropZone.target(at: CGPoint(x: 100, y: 69), in: g) == .tabBar(.main))
        #expect(TabDropZone.target(at: CGPoint(x: 100, y: 70), in: g) == .body(.main))
    }

    @Test func outsideContainerIsNil() {
        let g = Self.geo(bottomVisible: true, sideVisible: true)
        #expect(TabDropZone.target(at: CGPoint(x: -1, y: 100), in: g) == nil)
        #expect(TabDropZone.target(at: CGPoint(x: 500, y: 801), in: g) == nil)
        #expect(TabDropZone.target(at: CGPoint(x: 1001, y: 100), in: g) == nil)
    }

    @Test func toolbarAreaWithoutToggleIsNil() {
        let g = Self.geo(bottomVisible: true, sideVisible: true)
        #expect(TabDropZone.target(at: CGPoint(x: 300, y: 20), in: g) == nil)
    }

    @Test func areaRectIsNilForVisibleRegions() {
        let g = Self.geo(bottomVisible: true, sideVisible: true)
        #expect(TabDropZone.areaRect(for: .bottom, in: g) == nil)
        #expect(TabDropZone.areaRect(for: .side, in: g) == nil)
        #expect(TabDropZone.areaRect(for: .main, in: g) == nil)
    }

    @Test func resultRectIsVisibleOrWouldBe() {
        let open = Self.geo(bottomVisible: true, sideVisible: true)
        #expect(TabDropZone.resultRect(for: .main, in: open) == CGRect(x: 0, y: 40, width: 700, height: 520))
        #expect(TabDropZone.resultRect(for: .bottom, in: open) == CGRect(x: 0, y: 560, width: 700, height: 240))
        let closed = Self.geo(bottomVisible: false, sideVisible: false)
        #expect(TabDropZone.resultRect(for: .bottom, in: closed) == Self.resultBottom)
        #expect(TabDropZone.resultRect(for: .side, in: closed) == Self.resultSide)
    }

    @Test func togglesAreNilWhenRegionVisible() {
        let g = Self.geo(bottomVisible: true, sideVisible: true)
        #expect(TabDropZone.target(at: CGPoint(x: 970, y: 20), in: g) == nil)
        #expect(TabDropZone.target(at: CGPoint(x: 930, y: 20), in: g) == nil)
    }
}
