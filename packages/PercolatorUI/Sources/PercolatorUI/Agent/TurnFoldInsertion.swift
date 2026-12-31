import Foundation
import PercolatorProtocol
import SwiftUI

/// Folds the turns of an `IncrementalTranscript` output (#1508, `TurnFolding`) keeping its change hint true (#628): only
/// the turns from the first one the base changed in (or whose fold was opened or closed, or the live one) are folded
/// again; the rows before them are the last output's, so the table still patches only what changed. One per host.
@MainActor
final class TurnFoldInsertion {
    /// A turn of the last output: where its prompt is in the base and in the output, and its folds' keys and states (its
    /// own, if any, then each woken turn's).
    private struct Turn {
        let base: Int
        let output: Int
        let folds: [(key: String, isExpanded: Bool)]
        /// Its image gallery (#1522): a pick changes what it shows.
        let gallery: TurnGallery?
    }

    private var baseGeneration = 0
    private var outputGeneration = 0
    private var output = TranscriptRows()
    private var turns: [Turn] = []
    private var isTurnActive = false
    private var turnStartedAt: Date?
    /// The turn the base starts inside (#1610): its record's `base` is `cutBase`, its prompt no row of the base.
    private var cut: CutTurn?
    private static let cutBase = -1

    /// `TurnFolding.rows` over an incremental output: the turns from the first that may differ folded again, the hint
    /// mapped onto them.
    func rows(_ base: TranscriptRows, isExpanded: (String) -> Bool, isTurnActive: Bool, turnStartedAt: Date? = nil,
              cut: CutTurn? = nil) -> TranscriptRows {
        let cut = TurnFolding.cut(cut, heading: base)
        let refold = cut == self.cut ? firstTurn(base, isExpanded: isExpanded, isTurnActive: isTurnActive, turnStartedAt: turnStartedAt) : Self.all
        defer { (baseGeneration, self.isTurnActive, self.turnStartedAt, self.cut) = (base.generation, isTurnActive, turnStartedAt, cut) }
        guard let refold else { return output }
        let (baseStart, outputStart) = refold == Self.all ? (cut == nil ? 0 : Self.cutBase, 0) : (turns[refold].base, turns[refold].output)
        let suffix = TurnFolding.rows(Array(base[max(baseStart, 0)...]), isExpanded: isExpanded, isTurnActive: isTurnActive,
                                      turnStartedAt: turnStartedAt, cut: baseStart == Self.cutBase ? cut : nil)
        var rows = output
        rows.truncate(to: outputStart)
        rows.append(contentsOf: suffix)
        turns.removeSubrange(max(refold, 0)...)
        record(base: base, cut: cut, from: baseStart, output: rows, outputFrom: outputStart)
        rows.changes = refold == Self.all ? nil
            : TranscriptRowChanges(previous: outputGeneration, stablePrefix: outputStart, changed: [])
        rows.generation = IncrementalTranscript.nextGeneration()
        (outputGeneration, output) = (rows.generation, rows)
        return rows
    }

    /// `firstTurn`'s "every row": no last output to build on, or a base it can't follow.
    private static let all = -1

    /// The first turn of the last output to fold again: nil = none (the last output stands), `all` = everything.
    private func firstTurn(_ base: TranscriptRows, isExpanded: (String) -> Bool, isTurnActive: Bool, turnStartedAt: Date?) -> Int? {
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
            if turn.folds.contains(where: { isExpanded($0.key) != $0.isExpanded }) { refold(index) }
            if let gallery = turn.gallery {
                let picked = gallery.images.first { isExpanded(TurnGallery.pickKey(promptID: gallery.promptID, imageID: $0.id)) }
                if picked?.id != gallery.pickedID { refold(index) }
            }
        }
        if isTurnActive != self.isTurnActive || turnStartedAt != self.turnStartedAt, !turns.isEmpty { refold(turns.count - 1) }
        return first
    }

    /// Where each prompt from `from` on is, in the base and in the output (`cut`'s first, from `cutBase`).
    private func record(base: TranscriptRows, cut: CutTurn?, from: Int, output: TranscriptRows, outputFrom: Int) {
        let tail = TurnFolding.tailStart(base)
        var outputIndex = outputFrom
        for index in from ..< max(tail, from) where index == Self.cutBase || TurnFolding.isPrompt(base[index]) {
            let id = index == Self.cutBase ? cut?.prompt.id : base[index].id
            while outputIndex < output.count, output[outputIndex].id != id { outputIndex += 1 }
            var folds: [(String, Bool)] = []
            var gallery: TurnGallery?
            for row in output[min(outputIndex + 1, output.count)...] {
                if TurnFolding.isPrompt(row) { break }
                switch row {
                case .turnFold(let fold): folds.append((fold.id, fold.isExpanded))
                case .turnGallery(let shown): gallery = shown
                default: break
                }
            }
            turns.append(Turn(base: index, output: outputIndex, folds: folds, gallery: gallery))
        }
    }
}

extension EnvironmentValues {
    /// The transcript folds each turn's work under its prompt (#1508): the agent surface's, not every host's.
    @Entry var transcriptFoldsTurns = false
    /// A transcript shorter than its view loads older pages by itself (#1704): the agent surface's while its agent is
    /// followed live. Not a subagent's (Tasks): older pages of the conversation rarely add rows there.
    @Entry var transcriptFillsView = false
    /// The turn the loaded rows start inside (`Conversation.cutTurn`, #1610).
    @Entry var transcriptCutTurn: CutTurn?
    /// When the running turn began (`AgentActivity.turnStartedAt`): a woken turn's line ticks from it (#1668).
    @Entry var transcriptTurnStartedAt: Date?
}
