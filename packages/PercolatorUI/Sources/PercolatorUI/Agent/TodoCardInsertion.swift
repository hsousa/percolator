import Foundation

/// Adds the task card (#363) as the last row of an `IncrementalTranscript` output (after the activity line, queued
/// prompts and the exit row: nothing ever shows below it), keeping the output's change hint true (#628), so the table
/// still patches only what changed. One per surface, beside its transcript.
@MainActor
final class TodoCardInsertion {
    /// The generation of the last base output wrapped, and of what was handed out for it.
    private var baseGeneration = 0
    private var outputGeneration = 0
    /// Where the card was in the last output (the base's count then), and what it was.
    private var index: Int?
    private var card: TodoCard?
    /// The last output: handed out again for the same base and card (a body re-run for something else).
    private var output = TranscriptRows()

    /// The rows with the card last; live while a turn runs. The reference.
    static func rows(_ rows: [TranscriptRow], placement: TodoPlacement?, isTurnActive: Bool) -> [TranscriptRow] {
        guard let placement else { return rows }
        return rows + [.todos(TodoCard(items: placement.items, isLive: isTurnActive))]
    }

    /// `rows(_:placement:isTurnActive:)` over an incremental output: the base (shared chunks) plus the card, the hint
    /// mapped onto it.
    func rows(_ base: TranscriptRows, placement: TodoPlacement?, isTurnActive: Bool) -> TranscriptRows {
        defer { baseGeneration = base.generation }
        let newCard = placement.map { TodoCard(items: $0.items, isLive: isTurnActive) }
        let newIndex = newCard.map { _ in base.count }
        if base.generation == baseGeneration, outputGeneration != 0, newIndex == index, newCard == card { return output }
        var rows = base
        if let newCard {
            rows.append(.todos(newCard))
        } else if index == nil {
            // No card before or now: the base as is, its hint already about what was handed out.
            (outputGeneration, output) = (base.generation, base)
            return base
        }
        rows.changes = hint(base, newIndex: newIndex, newCard: newCard)
        rows.generation = IncrementalTranscript.nextGeneration()
        (outputGeneration, output, index, card) = (rows.generation, rows, newIndex, newCard)
        return rows
    }

    /// The base's hint as one about the rows with the card against the last output; nil when the base's isn't about the
    /// base wrapped last. The card is last, so the base's rows keep their places: a stable prefix that reaches the card's
    /// place (old or new) stops there.
    private func hint(_ base: TranscriptRows, newIndex: Int?, newCard: TodoCard?) -> TranscriptRowChanges? {
        guard let changes = base.changes, changes.previous == baseGeneration, outputGeneration != 0 else { return nil }
        if let newIndex, newIndex == index {
            var changed = changes.changed
            if newCard != card, newIndex < changes.stablePrefix { changed.insert(newIndex) }
            return TranscriptRowChanges(previous: outputGeneration, stablePrefix: changes.stablePrefix, changed: changed)
        }
        let stable = min(changes.stablePrefix, newIndex ?? .max, index ?? .max)
        return TranscriptRowChanges(previous: outputGeneration, stablePrefix: stable,
                                    changed: changes.changed.filteredIndexSet { $0 < stable })
    }
}
