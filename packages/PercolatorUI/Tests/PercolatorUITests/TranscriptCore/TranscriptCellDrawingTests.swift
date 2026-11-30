import CoreGraphics
import Testing
@testable import PercolatorUI

/// #1115: the drawn cell's bitmap keeps its size while the row's height animates (a resized layer scales its contents),
/// and a collapse keeps drawing the state before it until the cell is down to its new height.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TranscriptCellDrawingTests {
    static let layout = row()

    static func row(id: String = "t", version: Int = 1) -> RowLayout {
        RowLayout(id: id, version: version, context: TranscriptCellPlacementTests.context, pieces: [], height: 100,
                  collapsedHeight: 20, toggle: CGRect(x: 0, y: 0, width: 100, height: 20))
    }
    static let open: Expansion = ["t": true]
    static let closed: Expansion = ["t": false]

    /// The drawing after the row, shown `from`, took `to`.
    static func toggled(from: Expansion, to: Expansion) -> TranscriptCellDrawing {
        var drawing = TranscriptCellDrawing()
        drawing.take(layout, expansion: from, replacing: nil)
        drawing.take(layout, expansion: to, replacing: (layout.id, from))
        return drawing
    }

    /// The cell animating between the heights never sizes the canvas: it has the drawn state's height throughout.
    @Test(arguments: [20.0, 47.5, 100])
    func theCanvasKeepsTheDrawingsHeight(cellHeight: Double) {
        let cell = CGSize(width: 400, height: cellHeight)
        let expanding = Self.toggled(from: Self.closed, to: Self.open)
        #expect(expanding.canvas(Self.layout, expansion: Self.open, cell: cell) == CGRect(x: 0, y: 0, width: 400, height: 100))
        let collapsing = Self.toggled(from: Self.open, to: Self.closed)
        #expect(collapsing.canvas(Self.layout, expansion: Self.closed, cell: cell) == CGRect(x: 0, y: 0, width: 400, height: 100))
    }

    @Test func anExpandDrawsTheNewStateAtOnce() {
        #expect(Self.toggled(from: Self.closed, to: Self.open).shown(Self.open) == Self.open)
    }

    @Test func aCollapseDrawsTheStateBeforeIt() {
        #expect(Self.toggled(from: Self.open, to: Self.closed).shown(Self.closed) == Self.open)
    }

    /// Before the height pass (the cell still tall) and during the animation (its bounds already short) the collapse
    /// goes on; once the cell is down and still, it ends, once.
    @Test func aCollapseEndsWhenTheCellIsDownAndStill() {
        var drawing = Self.toggled(from: Self.open, to: Self.closed)
        func settle(_ cellHeight: Double, animating: Bool) -> Bool {
            drawing.settle(Self.layout, expansion: Self.closed, cellHeight: cellHeight, animating: animating)
        }
        let beforeThePass = settle(100, animating: false), inTheAnimation = settle(20, animating: true)
        #expect(!beforeThePass)
        #expect(!inTheAnimation)
        #expect(drawing.shown(Self.closed) == Self.open)
        let down = settle(20, animating: false)
        #expect(down)
        #expect(drawing.shown(Self.closed) == Self.closed)
        #expect(drawing.canvas(Self.layout, expansion: Self.closed, cell: CGSize(width: 400, height: 20)).height == 20)
        let again = settle(20, animating: false)
        #expect(!again)
    }

    @Test func expandingAgainEndsACollapse() {
        var drawing = Self.toggled(from: Self.open, to: Self.closed)
        drawing.take(Self.layout, expansion: Self.open, replacing: (Self.layout.id, Self.closed))
        #expect(drawing.shown(Self.open) == Self.open)
    }

    /// A new version of the row in the same state (content landing) leaves a collapse running.
    @Test func aNewVersionKeepsACollapse() {
        var drawing = Self.toggled(from: Self.open, to: Self.closed)
        let next = Self.row(version: 2)
        drawing.take(next, expansion: Self.closed, replacing: (next.id, Self.closed))
        #expect(drawing.shown(Self.closed) == Self.open)
    }

    /// A reused cell never draws the last row's state.
    @Test func anotherRowEndsACollapse() {
        var drawing = Self.toggled(from: Self.open, to: Self.closed)
        let other = Self.row(id: "u")
        drawing.take(other, expansion: [:], replacing: (Self.layout.id, Self.closed))
        #expect(drawing.shown([:]) == [:])
    }

    /// A second fold collapsing before the first is down keeps the first state drawn: nothing vanishes early.
    @Test func aSecondCollapseKeepsTheFirstState() {
        var layout = RowLayout(id: "g", version: 1, context: TranscriptCellPlacementTests.context, pieces: [], height: 80)
        layout.folds = ["a", "b"].enumerated().map { index, key in
            let start = Double(20 + index * 30)
            return Fold(key: key, expandsByDefault: true, start: start, end: start + 20,
                        toggle: CGRect(x: 0, y: start - 10, width: 100, height: 10), chevron: nil)
        }
        let both: Expansion = ["a": true, "b": true], one: Expansion = ["a": false, "b": true]
        let none: Expansion = ["a": false, "b": false]
        var drawing = TranscriptCellDrawing()
        drawing.take(layout, expansion: one, replacing: (layout.id, both))
        drawing.take(layout, expansion: none, replacing: (layout.id, one))
        #expect(drawing.shown(none) == both)
        #expect(drawing.canvas(layout, expansion: none, cell: CGSize(width: 400, height: 40)).height == 80)
    }
}
