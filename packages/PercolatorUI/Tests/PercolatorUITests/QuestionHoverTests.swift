import CoreGraphics
import Testing
@testable import PercolatorUI

/// The question card's hover rule (#770): two options (0, 1) and Other (2) stacked in a card that also holds a header
/// and the preview pane.
@Suite(.timeLimit(.minutes(1))) struct QuestionHoverTests {
    static let card = CGRect(x: 0, y: 0, width: 400, height: 300)
    static let rows: [Int: CGRect] = [
        0: CGRect(x: 0, y: 50, width: 200, height: 40),
        1: CGRect(x: 0, y: 90, width: 200, height: 40),
        2: CGRect(x: 0, y: 130, width: 200, height: 40),
    ]
    /// The header, above the rows.
    static let header = CGPoint(x: 100, y: 20)
    /// The preview pane, beside the rows.
    static let pane = CGPoint(x: 300, y: 100)

    private func pointed(_ hover: inout QuestionHover, at location: CGPoint?, rows: [Int: CGRect] = Self.rows) {
        // Each row asks for itself, in any order.
        for (row, frame) in rows { hover.point(at: location, row: row, frame: frame, optionCount: 2) }
        hover.pointCard(at: location, frame: Self.card)
    }

    @Test func anOptionUnderThePointerIsHoveredAndShowsItsPreview() {
        var hover = QuestionHover()
        pointed(&hover, at: CGPoint(x: 10, y: 100))
        #expect(hover == QuestionHover(hovered: 1, pointer: 1))
        pointed(&hover, at: CGPoint(x: 10, y: 60))
        #expect(hover == QuestionHover(hovered: 0, pointer: 0))
    }

    @Test func movingOnInsideTheCardKeepsThePreview() {
        var hover = QuestionHover()
        pointed(&hover, at: CGPoint(x: 10, y: 100))
        pointed(&hover, at: Self.pane)
        #expect(hover == QuestionHover(hovered: 1, pointer: nil))
        pointed(&hover, at: Self.header)
        #expect(hover == QuestionHover(hovered: 1, pointer: nil))
    }

    /// A pick clears the hovered option (the chosen one's preview shows) until the pointer enters a row again.
    @Test func aPickHoldsUntilTheNextRowIsEntered() {
        var hover = QuestionHover()
        pointed(&hover, at: CGPoint(x: 10, y: 100))
        hover.hovered = nil
        pointed(&hover, at: CGPoint(x: 20, y: 110))
        #expect(hover == QuestionHover(hovered: nil, pointer: 1))
        pointed(&hover, at: CGPoint(x: 10, y: 60))
        #expect(hover == QuestionHover(hovered: 0, pointer: 0))
    }

    @Test func otherShowsItsKeycapButNoPreview() {
        var hover = QuestionHover()
        pointed(&hover, at: CGPoint(x: 10, y: 100))
        pointed(&hover, at: CGPoint(x: 10, y: 150))
        #expect(hover == QuestionHover(hovered: 1, pointer: 2))
    }

    @Test(arguments: [CGPoint(x: 10, y: 350), nil] as [CGPoint?])
    func leavingTheCardClearsBoth(location: CGPoint?) {
        var hover = QuestionHover()
        pointed(&hover, at: CGPoint(x: 10, y: 100))
        pointed(&hover, at: location)
        #expect(hover == QuestionHover())
    }

    @Test func rowsNotLaidOutYetHoverNothing() {
        var hover = QuestionHover()
        pointed(&hover, at: CGPoint(x: 10, y: 100), rows: [:])
        #expect(hover == QuestionHover())
    }

    /// Rows that touch share no point: the edge is the lower one's.
    @Test func aSharedEdgeIsOneRows() {
        var hover = QuestionHover()
        pointed(&hover, at: CGPoint(x: 10, y: 90))
        #expect(hover.pointer == 1)
    }

    /// A row of a layout no longer shown said the pointer was on it: the next move over the shown row corrects it.
    @Test func aStaleRowIsCorrectedByTheNextMove() {
        var hover = QuestionHover()
        hover.point(at: CGPoint(x: 10, y: 85), row: 1, frame: CGRect(x: 0, y: 80, width: 400, height: 30), optionCount: 2)
        #expect(hover.pointer == 1)
        pointed(&hover, at: CGPoint(x: 10, y: 86))
        #expect(hover == QuestionHover(hovered: 0, pointer: 0))
    }

    /// SwiftUI's `onHover` path (iOS, hosts without a `QuestionPointer`): the same rules.
    @Test func onHoverEventsFollowTheSameRules() {
        var hover = QuestionHover()
        hover.entered(row: 1, optionCount: 2)
        #expect(hover == QuestionHover(hovered: 1, pointer: 1))
        hover.entered(row: 2, optionCount: 2)
        hover.exited(row: 1)
        #expect(hover == QuestionHover(hovered: 1, pointer: 2))
        hover.exited(row: 2)
        #expect(hover == QuestionHover(hovered: 1, pointer: nil))
        hover.leftCard()
        #expect(hover == QuestionHover())
    }
}
