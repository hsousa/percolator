import Foundation
import Testing
@testable import PercolatorUI

/// #984: the item column a host without a table (the iOS collection view) places its cells by: tops from heights under
/// a top inset, what lies at an offset, the items in a band, and changes moving only what follows them.
@Suite(.timeLimit(.minutes(1))) struct TranscriptStackGeometryTests {
    static let sample = TranscriptStackGeometry(topInset: 10, heights: [20, 30, 40, 50])

    @Test func topsFollowTheInsetAndHeights() {
        let geometry = Self.sample
        #expect(geometry.count == 4)
        #expect((0 ..< 4).map(geometry.top(ofItem:)) == [10, 30, 60, 100])
        #expect((0 ..< 4).map(geometry.height(ofItem:)) == [20, 30, 40, 50])
        #expect(geometry.contentHeight == 150)
        #expect(geometry.rect(ofItem: 2, width: 300) == CGRect(x: 0, y: 60, width: 300, height: 40))
    }

    /// Out of range: no rect, no height; the top of one past the end is the content's bottom (an insertion point).
    @Test func outOfRangeItemsAreEmpty() {
        let geometry = Self.sample
        #expect(geometry.height(ofItem: 9) == 0)
        #expect(geometry.height(ofItem: -1) == 0)
        #expect(geometry.top(ofItem: 4) == 150)
        #expect(geometry.top(ofItem: -1) == 10)
        #expect(TranscriptStackGeometry().contentHeight == 0)
    }

    /// No items yet (before the first geometry, or replaced by none): every top is the inset, never a trap.
    @Test func anEmptyGeometryPutsEveryTopAtTheInset() {
        let geometry = TranscriptStackGeometry(topInset: 10, heights: [])
        #expect([0, 1, 5].map(geometry.top(ofItem:)) == [10, 10, 10])
        #expect(geometry.rect(ofItem: 1, width: 300) == CGRect(x: 0, y: 10, width: 300, height: 0))
    }

    @Test func hitsNameWhatLiesAtAnOffset() {
        let geometry = Self.sample
        #expect(geometry.hit(atOffset: -5) == .above)
        #expect(geometry.hit(atOffset: 9.9) == .above)
        #expect(geometry.hit(atOffset: 10) == .item(0))
        #expect(geometry.hit(atOffset: 29.9) == .item(0))
        #expect(geometry.hit(atOffset: 30) == .item(1))
        #expect(geometry.hit(atOffset: 149) == .item(3))
        #expect(geometry.hit(atOffset: 150) == .none)
        #expect(TranscriptStackGeometry().hit(atOffset: 0) == .none)
    }

    /// The items a band overlaps (an item touching an edge only is outside), clamped to the items.
    @Test func itemsInABand() {
        let geometry = Self.sample
        #expect(geometry.items(from: 0, to: 10) == 0 ..< 0)
        #expect(geometry.items(from: 0, to: 11) == 0 ..< 1)
        #expect(geometry.items(from: 35, to: 65) == 1 ..< 3)
        #expect(geometry.items(from: 30, to: 60) == 1 ..< 2)
        #expect(geometry.items(from: 140, to: 900) == 3 ..< 4)
        #expect(geometry.items(from: 150, to: 900) == 4 ..< 4)
        #expect(geometry.items(from: -100, to: 900) == 0 ..< 4)
        #expect(geometry.items(from: 50, to: 50) == 1 ..< 1, "an empty band holds nothing (at the item holding it)")
        #expect(TranscriptStackGeometry().items(from: 0, to: 100) == 0 ..< 0)
    }

    /// Zero-height items (a collapsed spacer) hold no offset: hits and bands pass them.
    @Test func zeroHeightItemsTakeNoOffset() {
        let geometry = TranscriptStackGeometry(topInset: 0, heights: [10, 0, 10])
        #expect(geometry.hit(atOffset: 10) == .item(2))
        #expect(geometry.items(from: 5, to: 15) == 0 ..< 3)
        #expect(geometry.items(from: 10, to: 15) == 2 ..< 3)
    }

    /// A height change moves only the items after it; the inset moves every item.
    @Test func changesMoveWhatFollows() {
        var geometry = Self.sample
        geometry.setHeights([1: 5, 3: 0])
        #expect((0 ..< 4).map(geometry.top(ofItem:)) == [10, 30, 35, 75])
        #expect(geometry.contentHeight == 75)
        geometry.topInset = 0
        #expect((0 ..< 4).map(geometry.top(ofItem:)) == [0, 20, 25, 65])
        geometry.setHeights([7: 100, -1: 3])
        #expect(geometry.contentHeight == 65, "heights of items that aren't there change nothing")
    }

    /// Items replaced at once (an applied diff): the column is the new heights', the inset kept.
    @Test func replacingTheItems() {
        var geometry = Self.sample
        geometry.replace(heights: [1, 2])
        #expect(geometry.count == 2)
        #expect(geometry.topInset == 10)
        #expect(geometry.contentHeight == 13)
        geometry.replace(heights: [])
        #expect(geometry.contentHeight == 10)
        #expect(geometry.hit(atOffset: 10) == .none)
    }

    /// Negative heights (never a layout's) count as zero, so tops never run backwards.
    @Test func negativeHeightsCountAsZero() {
        let geometry = TranscriptStackGeometry(topInset: 0, heights: [10, -5, 10])
        #expect(geometry.height(ofItem: 1) == 0)
        #expect(geometry.top(ofItem: 2) == 10)
    }
}
