import Foundation
import SwiftUI

/// Folds the turns of an `IncrementalTranscript` output (#1508, `TurnFolding`) keeping its change hint true (#628): only
/// the turns from the first one the base changed in (or whose fold was opened or closed, or the live one) are folded
/// again; the rows before them are the last output's, so the table still patches only what changed. One per host.
@MainActor
final class TurnFoldInsertion {
    /// A turn of the last output: where its prompt is in the base and in the output, and its fold's key and state (nil
    /// without a fold).
    private struct Turn {
        let base: Int
        let output: Int
        let fold: (key: String, isExpanded: Bool)?
        /// Its image gallery (#1522): a pick changes what it shows.
        let gallery: TurnGallery?
    }

    private var baseGeneration = 0
    private var outputGeneration = 0
    private var output = TranscriptRows()
    private var turns: [Turn] = []
    private var isTurnActive = false

    /// `TurnFolding.rows` over an incremental output: the turns from the first that may differ folded again, the hint
    /// mapped onto them.
    func rows(_ base: TranscriptRows, isExpanded: (String) -> Bool, isTurnActive: Bool) -> TranscriptRows {
        let refold = firstTurn(base, isExpanded: isExpanded, isTurnActive: isTurnActive)
        defer { (baseGeneration, self.isTurnActive) = (base.generation, isTurnActive) }
        guard let refold else { return output }
        let (baseStart, outputStart) = refold == Self.all ? (0, 0) : (turns[refold].base, turns[refold].output)
        let suffix = TurnFolding.rows(Array(base[baseStart...]), isExpanded: isExpanded, isTurnActive: isTurnActive)
        var rows = output
        rows.truncate(to: outputStart)
        rows.append(contentsOf: suffix)
        turns.removeSubrange(max(refold, 0)...)
        record(base: base, from: baseStart, output: rows, outputFrom: outputStart)
        rows.changes = refold == Self.all ? nil
            : TranscriptRowChanges(previous: outputGeneration, stablePrefix: outputStart, changed: [])
        rows.generation = IncrementalTranscript.nextGeneration()
        (outputGeneration, output) = (rows.generation, rows)
        return rows
    }

    /// `firstTurn`'s "every row": no last output to build on, or a base it can't follow.
    private static let all = -1

    /// The first turn of the last output to fold again: nil = none (the last output stands), `all` = everything.
    private func firstTurn(_ base: TranscriptRows, isExpanded: (String) -> Bool, isTurnActive: Bool) -> Int? {
        guard outputGeneration != 0, base.generation != 0 else { return Self.all }
        var first: Int?
        func refold(_ turn: Int) { first = min(first ?? .max, turn) }
        if base.generation != baseGeneration {
            guard let changes = base.changes, changes.previous == baseGeneration else { return Self.all }
            let from = min(changes.stablePrefix, changes.changed.first ?? .max)
            // The turn whose prompt is before the first change (a changed prompt changes where the turn above ends).
            guard let turn = turns.lastIndex(where: { $0.base < from }) else { return Self.all }
            refold(turn)
        }
        for (index, turn) in turns.enumerated() {
            if let fold = turn.fold, isExpanded(fold.key) != fold.isExpanded { refold(index) }
            if let gallery = turn.gallery {
                let picked = gallery.images.first { isExpanded(TurnGallery.pickKey(promptID: gallery.promptID, imageID: $0.id)) }
                if picked?.id != gallery.pickedID { refold(index) }
            }
        }
        if isTurnActive != self.isTurnActive, !turns.isEmpty { refold(turns.count - 1) }
        return first
    }

    /// Where each prompt from `from` on is, in the base and in the output.
    private func record(base: TranscriptRows, from: Int, output: TranscriptRows, outputFrom: Int) {
        let tail = TurnFolding.tailStart(base)
        var outputIndex = outputFrom
        for index in from ..< max(tail, from) where TurnFolding.isPrompt(base[index]) {
            while outputIndex < output.count, output[outputIndex].id != base[index].id { outputIndex += 1 }
            var fold: (String, Bool)?
            if outputIndex + 1 < output.count, case .turnFold(let turnFold) = output[outputIndex + 1] {
                fold = (turnFold.id, turnFold.isExpanded)
            }
            var gallery: TurnGallery?
            for row in output[min(outputIndex + 1, output.count)...] {
                if TurnFolding.isPrompt(row) { break }
                if case .turnGallery(let shown) = row {
                    gallery = shown
                    break
                }
            }
            turns.append(Turn(base: index, output: outputIndex, fold: fold, gallery: gallery))
        }
    }
}

extension EnvironmentValues {
    /// The transcript folds each turn's work under its prompt (#1508): the agent surface's, not every host's.
    @Entry var transcriptFoldsTurns = false
}
