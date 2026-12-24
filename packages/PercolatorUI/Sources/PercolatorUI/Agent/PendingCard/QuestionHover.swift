import CoreGraphics
import Observation
import SwiftUI

/// The question card's hover (#770): the row under the pointer (its keycap and highlight) and the option whose preview
/// the pane shows. Rows are numbered as the card's digits are: options `0..<optionCount`, then Other.
struct QuestionHover: Equatable {
    /// The option last under the pointer, whose preview the pane shows. Kept while the pointer moves on inside the card
    /// (into the pane to scroll or copy it); cleared when it leaves the card or an option is picked.
    var hovered: Int?
    /// The row under the pointer right now; Other = the options' count.
    var pointer: Int?

    /// The pointer entered row `row` (SwiftUI's `onHover`).
    mutating func entered(row: Int, optionCount: Int) {
        pointer = row
        if row < optionCount { hovered = row }
    }

    /// The pointer left row `row` (SwiftUI's `onHover`): another row it entered first stays.
    mutating func exited(row: Int) {
        if pointer == row { pointer = nil }
    }

    /// The pointer left the card.
    mutating func leftCard() {
        hovered = nil
        pointer = nil
    }

    /// The pointer at `location` (nil = off the transcript) against row `row`'s own frame, in the same space: the Mac
    /// transcript's hover, from its table's tracking area (`QuestionPointer`). Each row asks for itself, in any order. As
    /// with `onHover`, an option becomes the hovered one on entering it: after a pick the chosen option's preview shows
    /// until the pointer enters a row.
    mutating func point(at location: CGPoint?, row: Int, frame: CGRect, optionCount: Int) {
        if let location, frame.contains(location) {
            if pointer != row { entered(row: row, optionCount: optionCount) }
        } else {
            exited(row: row)
        }
    }

    /// The pointer at `location` against the card's own frame: outside it, nothing is hovered.
    mutating func pointCard(at location: CGPoint?, frame: CGRect) {
        if location.map(frame.contains) != true, self != QuestionHover() { leftCard() }
    }
}

/// Where the pointer is over a hosted question card (#770), in `QuestionPointer.space` (the hosting view's top-left
/// origin). The Mac transcript sets it from its table's one tracking area: SwiftUI's own hover never fired inside the
/// cell's hosting view in the UI-test VM, though the view got every move. Without one (iOS, other hosts) the card
/// follows SwiftUI's `onHover`.
@MainActor @Observable final class QuestionPointer {
    nonisolated static let space = "question-pointer"

    var location: CGPoint?
}

extension EnvironmentValues {
    @Entry var questionPointer: QuestionPointer?
}
