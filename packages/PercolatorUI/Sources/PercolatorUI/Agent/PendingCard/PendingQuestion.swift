import Foundation
import PercolatorClient
import PercolatorProtocol

/// What waits on the person as the transcript's last row (#939, #941): a question (`AskUserQuestion`), a tool approval, a
/// spawn approval, the merge queue's approval (#1592) or a held message. The type keeps its name from #939.
public struct PendingQuestion: Equatable, Identifiable, Sendable {
    public enum Payload: Hashable, Sendable {
        case request(PermissionRequest)
        case spawn(PendingSpawnPlan)
        case merge(PendingMergeConsent)
        case held(HeldSessionMessage)
    }

    public let payload: Payload

    public init(request: PermissionRequest) { payload = .request(request) }
    public init(spawn: PendingSpawnPlan) { payload = .spawn(spawn) }
    public init(merge: PendingMergeConsent) { payload = .merge(merge) }
    public init(held: HeldSessionMessage) { payload = .held(held) }

    /// The permission request behind a question or tool approval row; nil for the others.
    public var request: PermissionRequest? {
        if case .request(let request) = payload { request } else { nil }
    }

    public var id: String {
        switch payload {
        case .request(let request): Self.idPrefix + request.id
        case .spawn(let spawn): Self.spawnPrefix + spawn.id
        case .merge(let merge): Self.mergePrefix + merge.id
        case .held(let held): Self.heldPrefix + held.id
        }
    }
    static let idPrefix = "pending-question-"
    static let spawnPrefix = "pending-spawn-"
    static let mergePrefix = "pending-merge-"
    static let heldPrefix = "pending-held-"
}

/// Puts pending questions at the end of an `IncrementalTranscript` output, after the task card (what needs the person is
/// always the transcript's end), and hides their tool calls meanwhile: the call shows again once it has a result (its
/// record, `QuestionRecord`), or once the turn is over without one (Not answered). Only the current turn's calls (after
/// the last prompt) hide: while it runs, an unanswered call is about to be (or was just) a card. Approvals are no rows.
/// Keeps the output's change hint true (#628). One per surface, after `TodoCardInsertion`.
@MainActor
final class PendingQuestionInsertion {
    private var baseGeneration = 0
    private var outputGeneration = 0
    /// What the last output did to its base: where it first departed from it, the calls it hid, the cards it added.
    private var cut: Int?
    private var hiddenIDs: [String] = []
    private var trailing: [TranscriptRow] = []
    private var output = TranscriptRows()

    /// The reference.
    static func rows(_ rows: [TranscriptRow], pending: [PermissionRequest], spawns: [PendingSpawnPlan] = [],
                     merge: PendingMergeConsent? = nil, held: [HeldSessionMessage] = [], isTurnActive: Bool) -> [TranscriptRow] {
        let questions = questionRequests(pending)
        let hidden = Set(hiddenIndices(rows, pending: questions, isTurnActive: isTurnActive))
        return rows.enumerated().filter { !hidden.contains($0.offset) }.map(\.element)
            + cards(pending, spawns: spawns, merge: merge, held: held)
    }

    func rows(_ base: TranscriptRows, pending: [PermissionRequest], spawns: [PendingSpawnPlan] = [],
              merge: PendingMergeConsent? = nil, held: [HeldSessionMessage] = [], isTurnActive: Bool) -> TranscriptRows {
        defer { baseGeneration = base.generation }
        let questions = Self.questionRequests(pending)
        let hidden = Self.hiddenIndices(base, pending: questions, isTurnActive: isTurnActive)
        let ids = hidden.map { base[$0].id }
        let cards = Self.cards(pending, spawns: spawns, merge: merge, held: held)
        if base.generation == baseGeneration, outputGeneration != 0, ids == hiddenIDs, cards == trailing { return output }
        guard !hidden.isEmpty || !cards.isEmpty else {
            if cut == nil || outputGeneration == 0 {
                // Nothing added before or now: the base as is, its hint already about what was handed out.
                (outputGeneration, output, cut, hiddenIDs, trailing) = (base.generation, base, nil, [], [])
                return base
            }
            var rows = base
            rows.changes = hint(base, newCut: base.count)
            rows.generation = IncrementalTranscript.nextGeneration()
            (outputGeneration, output, cut, hiddenIDs, trailing) = (rows.generation, rows, nil, [], [])
            return rows
        }
        let newCut = hidden.first ?? base.count
        var rows = base
        let hiddenSet = Set(hidden)
        let kept = (newCut ..< base.count).filter { !hiddenSet.contains($0) }.map { base[$0] }
        rows.truncate(to: newCut)
        rows.append(contentsOf: kept)
        rows.append(contentsOf: cards)
        rows.changes = hint(base, newCut: newCut)
        rows.generation = IncrementalTranscript.nextGeneration()
        (outputGeneration, output, cut, hiddenIDs, trailing) = (rows.generation, rows, newCut, ids, cards)
        return rows
    }

    /// The base's hint as one about the new output against the last; nil when the base's isn't about the base wrapped last.
    /// Both outputs equal their bases up to where they depart (a hidden call or the cards), so the prefix stops there.
    /// The same base (only the requests changed): nothing before that departure changed.
    private func hint(_ base: TranscriptRows, newCut: Int) -> TranscriptRowChanges? {
        guard outputGeneration != 0 else { return nil }
        if base.generation == baseGeneration {
            return TranscriptRowChanges(previous: outputGeneration, stablePrefix: min(newCut, cut ?? .max), changed: [])
        }
        guard let changes = base.changes, changes.previous == baseGeneration else { return nil }
        let stable = min(changes.stablePrefix, newCut, cut ?? .max)
        return TranscriptRowChanges(previous: outputGeneration, stablePrefix: stable, changed: changes.changed.filteredIndexSet { $0 < stable })
    }

    private static func questionRequests(_ pending: [PermissionRequest]) -> [PermissionRequest] {
        pending.filter { $0.questions?.isEmpty == false }
    }

    /// Requests (questions and tool approvals) first in their order, then spawn approvals, the merge queue's, then held messages.
    private static func cards(_ requests: [PermissionRequest], spawns: [PendingSpawnPlan], merge: PendingMergeConsent?,
                              held: [HeldSessionMessage]) -> [TranscriptRow] {
        requests.map { .pendingQuestion(PendingQuestion(request: $0)) }
            + spawns.map { .pendingQuestion(PendingQuestion(spawn: $0)) }
            + [merge].compactMap(\.self).map { .pendingQuestion(PendingQuestion(merge: $0)) }
            + held.map { .pendingQuestion(PendingQuestion(held: $0)) }
    }

    /// The current turn's unanswered question calls that hide, in order: a pending request's, or any while the turn runs
    /// or a pending request has no tool id (its call can't be told apart). Scans back to the last prompt only: cost = the
    /// current turn.
    static func hiddenIndices(_ rows: some BidirectionalCollection<TranscriptRow>, pending: [PermissionRequest],
                              isTurnActive: Bool) -> [Int] {
        let pendingTools = Set(pending.compactMap(\.toolUseID))
        let hidesAll = isTurnActive || pending.contains { $0.toolUseID == nil }
        guard hidesAll || !pendingTools.isEmpty else { return [] }
        var hidden: [Int] = []
        for (offset, row) in rows.reversed().enumerated() {
            if row.startsTurn { break }
            guard case .tool(let tool) = row, tool.name == AnsweredQuestions.toolName, tool.result == nil, tool.denial == nil,
                  hidesAll || pendingTools.contains(tool.id) else { continue }
            hidden.append(rows.count - 1 - offset)
        }
        return hidden.reversed()
    }
}
