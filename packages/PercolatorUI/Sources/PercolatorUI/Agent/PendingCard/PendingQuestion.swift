import Foundation
import PercolatorClient
import PercolatorProtocol

/// What waits on the person as the transcript's last row (#939, #941): the questions (`AskUserQuestion`; every pending
/// request's on one card, #1703), a tool approval, a spawn approval, a project an agent asks for (#1732) or the merge queue's approval (#1592). The type keeps
/// its name from #939.
public struct PendingQuestion: Equatable, Identifiable, Sendable {
    public enum Payload: Hashable, Sendable {
        /// Every pending question request, oldest first; never empty.
        case questions([PermissionRequest])
        /// A tool approval.
        case request(PermissionRequest)
        case spawn(PendingSpawnPlan)
        case project(PendingProjectRequest)
        case merge(PendingMergeConsent)
    }

    public let payload: Payload

    /// A request alone: a question card or a tool approval.
    public init(request: PermissionRequest) { payload = request.asksQuestions ? .questions([request]) : .request(request) }
    public init(questions: [PermissionRequest]) { payload = .questions(questions) }
    public init(spawn: PendingSpawnPlan) { payload = .spawn(spawn) }
    public init(project: PendingProjectRequest) { payload = .project(project) }
    public init(merge: PendingMergeConsent) { payload = .merge(merge) }

    /// The permission requests behind a question or tool approval row; none for the others.
    public var requests: [PermissionRequest] {
        switch payload {
        case .questions(let requests): requests
        case .request(let request): [request]
        case .spawn, .project, .merge: []
        }
    }

    public var id: String {
        switch payload {
        case .questions: Self.questionsID
        case .request(let request): Self.idPrefix + request.id
        case .spawn(let spawn): Self.spawnPrefix + spawn.id
        case .project(let project): Self.projectPrefix + project.id
        case .merge(let merge): Self.mergePrefix + merge.id
        }
    }
    /// One question card per transcript, the same row as requests come and go.
    static let questionsID = "pending-questions"
    static let idPrefix = "pending-question-"
    static let spawnPrefix = "pending-spawn-"
    static let projectPrefix = "pending-project-"
    static let mergePrefix = "pending-merge-"
}

extension PermissionRequest {
    /// Asks the person questions (`AskUserQuestion`) instead of approving a tool.
    var asksQuestions: Bool { questions?.isEmpty == false }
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
                     projects: [PendingProjectRequest] = [], merge: PendingMergeConsent? = nil, isTurnActive: Bool) -> [TranscriptRow] {
        let questions = questionRequests(pending)
        let hidden = Set(hiddenIndices(rows, pending: questions, isTurnActive: isTurnActive))
        return rows.enumerated().filter { !hidden.contains($0.offset) }.map(\.element)
            + cards(pending, spawns: spawns, projects: projects, merge: merge)
    }

    func rows(_ base: TranscriptRows, pending: [PermissionRequest], spawns: [PendingSpawnPlan] = [],
              projects: [PendingProjectRequest] = [], merge: PendingMergeConsent? = nil, isTurnActive: Bool) -> TranscriptRows {
        defer { baseGeneration = base.generation }
        let questions = Self.questionRequests(pending)
        let hidden = Self.hiddenIndices(base, pending: questions, isTurnActive: isTurnActive)
        let ids = hidden.map { base[$0].id }
        let cards = Self.cards(pending, spawns: spawns, projects: projects, merge: merge)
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
        pending.filter(\.asksQuestions)
    }

    /// Tool approvals in their order, the questions as one card (always after them, so it never moves as its requests come
    /// and go, #1703), then spawn approvals, then the projects asked for, then the merge queue's.
    private static func cards(
        _ requests: [PermissionRequest], spawns: [PendingSpawnPlan], projects: [PendingProjectRequest], merge: PendingMergeConsent?
    ) -> [TranscriptRow] {
        let questions = questionRequests(requests)
        return requests.filter { !$0.asksQuestions }.map { .pendingQuestion(PendingQuestion(request: $0)) }
            + (questions.isEmpty ? [] : [.pendingQuestion(PendingQuestion(questions: questions))])
            + spawns.map { .pendingQuestion(PendingQuestion(spawn: $0)) }
            + projects.map { .pendingQuestion(PendingQuestion(project: $0)) }
            + [merge].compactMap(\.self).map { .pendingQuestion(PendingQuestion(merge: $0)) }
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
