import CoreGraphics
import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct TabDropPresentationTests {
    static let container = CGRect(x: 0, y: 0, width: 1000, height: 800)
    static let resultSide = CGRect(x: 700, y: 0, width: 300, height: 800)
    static let resultBottom = CGRect(x: 0, y: 560, width: 700, height: 240)

    static func geo(bottomVisible: Bool, sideVisible: Bool) -> TabDropGeometry {
        let mainWidth: CGFloat = sideVisible ? 700 : 1000
        let mainHeight: CGFloat = bottomVisible ? 560 : 800
        return TabDropGeometry(
            main: CGRect(x: 0, y: 0, width: mainWidth, height: mainHeight),
            bottom: bottomVisible ? CGRect(x: 0, y: 560, width: mainWidth, height: 240) : nil,
            side: sideVisible ? resultSide : nil,
            resultBottom: resultBottom, resultSide: resultSide, stripHeight: 32,
            bottomToggle: nil, sideToggle: nil, container: container)
    }

    // MARK: Label

    @Test func labelNamesTheRegion() {
        let geometry = Self.geo(bottomVisible: true, sideVisible: true)
        #expect(TabDropPresentation.label(for: .body(.main), in: geometry) == "Move to Main")
        #expect(TabDropPresentation.label(for: .body(.bottom), in: geometry) == "Move to Bottom")
        #expect(TabDropPresentation.label(for: .strip(.side), in: geometry) == "Move to Side")
    }

    @Test func labelSaysOpensOnlyForCollapsedTargetOrToggle() {
        let collapsed = Self.geo(bottomVisible: false, sideVisible: false)
        #expect(TabDropPresentation.label(for: .area(.bottom), in: collapsed) == "Move to Bottom (opens)")
        #expect(TabDropPresentation.label(for: .area(.side), in: collapsed) == "Move to Side (opens)")
        #expect(TabDropPresentation.label(for: .body(.main), in: collapsed) == "Move to Main")
        // A toggle always opens its region (it is only a target while collapsed).
        let open = Self.geo(bottomVisible: true, sideVisible: true)
        #expect(TabDropPresentation.label(for: .toggle(.side), in: open) == "Move to Side (opens)")
        #expect(TabDropPresentation.label(for: .body(.side), in: open) == "Move to Side")
    }

    // MARK: Tint

    @Test func tintShowsTheResultingRegionInset() {
        let geometry = Self.geo(bottomVisible: false, sideVisible: false)
        let tint = TabDropPresentation.tint(for: .area(.side), in: geometry)
        #expect(tint == TabDropTint(region: .side, rect: Self.resultSide.insetBy(dx: 4, dy: 4), label: "Move to Side (opens)"))
        let toggle = TabDropPresentation.tint(for: .toggle(.bottom), in: geometry)
        #expect(toggle?.rect == Self.resultBottom.insetBy(dx: 4, dy: 4))
        #expect(TabDropPresentation.tint(for: .body(.main), in: geometry)?.rect == geometry.main.insetBy(dx: 4, dy: 4))
    }

    @Test func tintHidesOverStripsAndWithoutTarget() {
        let geometry = Self.geo(bottomVisible: true, sideVisible: true)
        #expect(TabDropPresentation.tint(for: .strip(.main), in: geometry) == nil)
        #expect(TabDropPresentation.tint(for: nil, in: geometry) == nil)
    }

    /// A collapsed region's drop area tints exactly the rect it opens at (no separate hint).
    @Test func anAreaTintsTheWouldBeRegion() {
        let geometry = Self.geo(bottomVisible: false, sideVisible: true)
        let tint = TabDropPresentation.tint(for: .area(.bottom), in: geometry)
        #expect(tint == TabDropTint(region: .bottom, rect: Self.resultBottom.insetBy(dx: 4, dy: 4), label: "Move to Bottom (opens)"))
    }

    // MARK: Insertion slot

    static let gap: CGFloat = 4
    /// Home 10..60, agent 64..140, diff 144..200, files 204..280 (workspace x).
    static let tabs: [(Surface, CGRect)] = [
        (.home, CGRect(x: 10, y: 0, width: 50, height: 24)),
        (.diff, CGRect(x: 64, y: 0, width: 76, height: 24)),
        (.files, CGRect(x: 144, y: 0, width: 56, height: 24)),
        (.settings, CGRect(x: 204, y: 0, width: 76, height: 24))
    ]

    static func slot(_ pointerX: CGFloat, source: Surface? = nil, pinned: Surface? = .home) -> TabInsertionSlot {
        TabDropPresentation.insertionSlot(pointerX: pointerX, tabs: tabs, source: source, pinned: pinned, gap: gap, emptyX: 12)
    }

    @Test func slotBeforeTheFirstTabWhoseMidpointIsRightOfThePointer() {
        #expect(Self.slot(90) == TabInsertionSlot(before: .diff, x: 62))   // diff mid 102
        #expect(Self.slot(110) == TabInsertionSlot(before: .files, x: 142)) // past diff's mid
        #expect(Self.slot(250) == TabInsertionSlot(before: nil, x: 282))    // past the last mid: end
    }

    @Test func aPointerExactlyOnAMidpointSlotsAfterThatTab() {
        // diff 64..140, mid 102: "right of the pointer" is strict, so the midpoint itself is past diff.
        #expect(Self.slot(102) == TabInsertionSlot(before: .files, x: 142))
        #expect(Self.slot(101.9) == TabInsertionSlot(before: .diff, x: 62))
    }

    @Test func slotNeverBeforePinnedHome() {
        // Over Home's left half: the first slot is still after Home.
        #expect(Self.slot(15) == TabInsertionSlot(before: .diff, x: 62))
        // Without a pinned Home it is an ordinary tab.
        #expect(Self.slot(15, pinned: nil) == TabInsertionSlot(before: .home, x: 8))
    }

    @Test func slotSkipsTheSourceTab() {
        // Dragging files: its own midpoint is ignored; the slot after diff is before settings.
        #expect(Self.slot(160, source: .files) == TabInsertionSlot(before: .settings, x: 202))
        // Dragging the last tab past everything: the end is after the last other tab.
        #expect(Self.slot(270, source: .settings) == TabInsertionSlot(before: nil, x: 202))
    }

    @Test func emptyStripSlotsAtItsStart() {
        let slot = TabDropPresentation.insertionSlot(pointerX: 300, tabs: [], source: nil, pinned: nil, gap: Self.gap, emptyX: 12)
        #expect(slot == TabInsertionSlot(before: nil, x: 12))
        let onlySource = TabDropPresentation.insertionSlot(
            pointerX: 300, tabs: [(.diff, CGRect(x: 10, y: 0, width: 50, height: 24))], source: .diff, pinned: nil, gap: Self.gap,
            emptyX: 12)
        #expect(onlySource == TabInsertionSlot(before: nil, x: 12))
    }
}
