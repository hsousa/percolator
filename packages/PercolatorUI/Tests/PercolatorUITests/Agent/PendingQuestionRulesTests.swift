import Foundation
@testable import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #939: what an `AskUserQuestion` row records once it is no longer pending.
@Suite(.timeLimit(.minutes(1))) struct QuestionRecordTests {
    static let input: JSONValue = .object(["questions": .array([
        .object([
            "question": .string("Where?"), "header": .string("Placement"), "multiSelect": .bool(false),
            "options": .array([
                .object(["label": .string("Inline (Recommended)"), "description": .string("Scrolls.")]),
                .object(["label": .string("Pinned"), "preview": .string("[P]")]),
            ]),
        ]),
        .object([
            "question": .string("Which?"), "multiSelect": .bool(true),
            "options": .array([.object(["label": .string("A")]), .object(["label": .string("B")]), .object(["label": .string("C")])]),
        ]),
    ])])

    static func row(result: ToolResult?, denial: AgentNotice? = nil) -> ToolRow {
        ToolRow(id: "k", name: "AskUserQuestion", input: input, result: result, children: [], denial: denial)
    }

    static func result(_ content: String, isError: Bool = false, answers: [QuestionAnswer]? = nil) -> ToolResult {
        ToolResult(toolUseID: "k", content: content, isError: isError, truncated: false, questionAnswers: answers)
    }

    @Test func answersPickTheirOptionsAndKeepWhatNoOptionNames() throws {
        let answers = [
            QuestionAnswer(question: "Where?", answer: "Inline (Recommended)", notes: "keep it", preview: nil),
            QuestionAnswer(question: "Which?", answer: "A, C, Something else"),
        ]
        let record = try #require(QuestionRecord.make(for: Self.row(result: Self.result("ok", answers: answers))))
        #expect(record.outcome == .answered)
        try #require(record.entries.count == 2)
        #expect(record.entries[0].header == "Placement")
        #expect(record.entries[0].options.map(\.label) == ["Inline (Recommended)", "Pinned"])
        #expect(record.entries[0].chosen == [0])
        #expect(record.entries[0].other == nil)
        #expect(record.entries[0].notes == "keep it")
        #expect(record.entries[1].multiSelect)
        #expect(record.entries[1].chosen == [0, 2])
        #expect(record.entries[1].other == "Something else")
        #expect(record.entries[1].answer == "A, C, Something else")
    }

    /// What the compact record shows after ↳: the chosen labels without "(Recommended)", then the typed text.
    @Test func theShownAnswerDropsTheRecommendedSuffix() throws {
        let answers = [
            QuestionAnswer(question: "Where?", answer: "Inline (Recommended)"),
            QuestionAnswer(question: "Which?", answer: "C, A, Something else"),
        ]
        let record = try #require(QuestionRecord.make(for: Self.row(result: Self.result("ok", answers: answers))))
        #expect(record.entries[0].shownAnswer == "Inline")
        #expect(record.entries[1].shownAnswer == "A, C, Something else")
        let skipped = try #require(QuestionRecord.make(for: Self.row(result: Self.result("The user skipped this question", isError: true))))
        #expect(skipped.entries[0].shownAnswer == nil)
    }

    /// A typed single answer that happens to contain ", " is the answer as typed, not split into options.
    @Test func aSingleChoiceTypedAnswerIsWhole() throws {
        let answers = [QuestionAnswer(question: "Where?", answer: "Pinned, but lower"), QuestionAnswer(question: "Which?", answer: "B")]
        let record = try #require(QuestionRecord.make(for: Self.row(result: Self.result("ok", answers: answers))))
        #expect(record.entries[0].chosen.isEmpty)
        #expect(record.entries[0].other == "Pinned, but lower")
    }

    @Test func skippedIsTheSkipDenial() throws {
        let skipped = try #require(QuestionRecord.make(for: Self.row(result: Self.result("Error: The user skipped this question", isError: true))))
        #expect(skipped.outcome == .skipped)
        #expect(skipped.entries.map(\.question) == ["Where?", "Which?"])
        #expect(skipped.entries.allSatisfy { $0.answer == nil })
    }

    /// One question skipped beside an answered one: the record is answered, that entry reads "Skipped".
    @Test func aQuestionSkippedBesideAnAnsweredOneReadsSkipped() throws {
        let answers = [QuestionAnswer(question: "Where?", answer: QuestionDraft.skipMessage), QuestionAnswer(question: "Which?", answer: "B")]
        let record = try #require(QuestionRecord.make(for: Self.row(result: Self.result("ok", answers: answers))))
        #expect(record.outcome == .answered)
        #expect(record.titleCount == 1)
        #expect(record.entries.map(\.isSkipped) == [true, false])
        #expect(record.entries.map(\.shownAnswer) == ["Skipped", "B"])
        #expect(record.entries[0].other == nil && record.entries[0].chosen.isEmpty)
    }

    /// Interrupted, denied by the provider, any other error, or no result at all (the agent exited): not answered.
    @Test func everythingElseIsNotAnswered() {
        let interrupted = Self.row(result: Self.result("[Request interrupted by user for tool use]", isError: true))
        #expect(QuestionRecord.make(for: interrupted)?.outcome == .notAnswered)
        #expect(QuestionRecord.make(for: Self.row(result: nil))?.outcome == .notAnswered)
        let denied = Self.row(result: nil, denial: AgentNotice(level: .warning, text: "Denied"))
        #expect(QuestionRecord.make(for: denied)?.outcome == .notAnswered)
    }

    /// Answers whose question isn't in the call (an older transcript's input) still record, option-less.
    @Test func answersWithoutTheirQuestionStillRecord() throws {
        let row = ToolRow(id: "k", name: "AskUserQuestion", input: .string("x"),
                          result: Self.result("ok", answers: [QuestionAnswer(question: "Q?", answer: "Yes")]), children: [])
        let record = try #require(QuestionRecord.make(for: row))
        #expect(record.entries.map(\.question) == ["Q?"])
        #expect(record.entries[0].options.isEmpty)
        #expect(record.entries[0].other == "Yes")
    }

    @Test func otherToolsRecordNothing() {
        #expect(QuestionRecord.make(for: ToolRow(id: "k", name: "Bash", input: Self.input, result: nil, children: [])) == nil)
        // A success without answers (a daemon before #407) stays a plain tool line.
        #expect(QuestionRecord.make(for: Self.row(result: Self.result("ok"))) == nil)
    }

    @Test func titlesNameTheOutcome() {
        #expect(QuestionRecord.title(.answered, count: 1) == "Answered")
        #expect(QuestionRecord.title(.answered, count: 2) == "Answered · 2 questions")
        #expect(QuestionRecord.title(.skipped, count: 1) == "Skipped")
        #expect(QuestionRecord.title(.notAnswered, count: 3) == "Not answered · turn stopped")
        #expect(QuestionRecord.toggleTitle(expanded: false, count: 1) == "Show question")
        #expect(QuestionRecord.toggleTitle(expanded: true, count: 2) == "Hide questions")
    }
}

/// #939: tabs never wrap or collapse: the strip scrolls to keep the current tab in view.
@Suite(.timeLimit(.minutes(1))) struct QuestionTabStripTests {
    /// Claude's worst case: 4 questions with 12-character headers in a 480 pt column (the strip a bit narrower).
    static let widths = [128.0, 131, 126, 130]
    static let spacing = 6.0
    static let viewport = 452.0

    @Test func aStripThatFitsNeverScrolls() {
        #expect(QuestionTabStrip.offset(current: 3, widths: [80, 80], spacing: 6, viewport: 452, offset: 0) == 0)
    }

    @Test func theCurrentTabIsBroughtIntoView() {
        let content = QuestionTabStrip.contentWidth(widths: Self.widths, spacing: Self.spacing)
        #expect(content > Self.viewport)
        let offset = QuestionTabStrip.offset(current: 3, widths: Self.widths, spacing: Self.spacing, viewport: Self.viewport, offset: 0)
        let start = Self.widths[0 ..< 3].reduce(0, +) + 3 * Self.spacing
        #expect(offset > 0)
        #expect(start >= offset)
        #expect(start + Self.widths[3] <= offset + Self.viewport)
        #expect(offset <= content - Self.viewport)
    }

    /// A current tab already in view (clear of the fades) keeps the strip where the person left it.
    @Test func aVisibleTabKeepsTheOffset() {
        #expect(QuestionTabStrip.offset(current: 1, widths: Self.widths, spacing: Self.spacing, viewport: Self.viewport, offset: 40) == 40)
    }

    /// Next from the last fully shown tab to one under the trailing fade scrolls.
    @Test func nextScrolls() {
        // A column narrow enough that the third tab ends under the trailing fade.
        let viewport = 400.0
        let first = QuestionTabStrip.offset(current: 0, widths: Self.widths, spacing: Self.spacing, viewport: viewport, offset: 0)
        #expect(first == 0)
        let third = QuestionTabStrip.offset(current: 2, widths: Self.widths, spacing: Self.spacing, viewport: viewport, offset: first)
        #expect(third > first)
    }

    @Test func fadesShowWhereTabsHide() {
        let content = QuestionTabStrip.contentWidth(widths: Self.widths, spacing: Self.spacing)
        #expect(QuestionTabStrip.fades(offset: 0, contentWidth: content, viewport: Self.viewport) == .init(leading: false, trailing: true))
        #expect(QuestionTabStrip.fades(offset: content - Self.viewport, contentWidth: content, viewport: Self.viewport) == .init(leading: true, trailing: false))
        #expect(QuestionTabStrip.fades(offset: 10, contentWidth: content, viewport: Self.viewport) == .init(leading: true, trailing: true))
        #expect(QuestionTabStrip.fades(offset: 0, contentWidth: 200, viewport: Self.viewport) == .init(leading: false, trailing: false))
    }
}

/// #939: a pending question is the transcript's last row (below the task card); its tool call hides meanwhile.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PendingQuestionInsertionTests {
    typealias C = TodoCardInsertionTests

    static func ask(_ id: String, result: ToolResult? = nil) -> TranscriptRow {
        .tool(ToolRow(id: id, name: "AskUserQuestion", input: QuestionRecordTests.input, result: result, children: []))
    }

    static func request(_ id: String, tool: String?) -> PermissionRequest {
        PermissionRequest(id: id, toolName: "AskUserQuestion", toolUseID: tool, input: QuestionRecordTests.input, description: nil,
                          questions: [UserQuestion(question: "Where?", header: nil, options: [], multiSelect: false)])
    }

    static let approval = PermissionRequest(id: "a", toolName: "Bash", toolUseID: "b", input: .object([:]), description: nil, questions: nil)
    static let todos = TranscriptRow.todos(TodoCard(items: C.items, isLive: true))

    @Test func thePendingCardIsLastBelowTheTaskCardAndItsCallHides() {
        let rows = [C.prompt("u0"), C.reply("r0"), Self.ask("k"), Self.todos]
        let request = Self.request("p", tool: "k")
        let out = PendingQuestionInsertion.rows(rows, pending: [request], isTurnActive: true)
        #expect(out == [C.prompt("u0"), C.reply("r0"), Self.todos, .pendingQuestion(PendingQuestion(request: request))])
        #expect(out.last?.id == "pending-questions")
    }

    /// Only the oldest pending request's card takes the keys; one just answered (no longer pending, its row about to go)
    /// never does, even with no other request left.
    @Test func onlyTheOldestPendingCardBindsTheKeys() {
        let first = Self.request("p1", tool: nil), second = Self.request("p2", tool: nil)
        #expect(PendingShortcuts.binds(requestID: "p1", pending: [first, second], composerFocused: false, surfaceHasFocus: true))
        #expect(!PendingShortcuts.binds(requestID: "p2", pending: [first, second], composerFocused: false, surfaceHasFocus: true))
        #expect(!PendingShortcuts.binds(requestID: "p1", pending: [second], composerFocused: false, surfaceHasFocus: true))
        #expect(!PendingShortcuts.binds(requestID: "p1", pending: [], composerFocused: false, surfaceHasFocus: true))
        #expect(!PendingShortcuts.binds(requestID: "p1", pending: [first], composerFocused: true, surfaceHasFocus: true))
        // The question card (#1703) has them while the oldest is one of its own, whichever; an older approval has them.
        func card(_ pending: [PermissionRequest]) -> Bool {
            PendingShortcuts.binds(requestIDs: ["p1", "p2"], pending: pending, composerFocused: false, surfaceHasFocus: true)
        }
        #expect(card([second, Self.approval]))
        #expect(!card([Self.approval, first, second]))
        #expect(!card([]))
    }

    /// A field follows its question to its new place, and its late write after the question went touches no other.
    @Test func aFieldWritesOnlyToItsOwnQuestion() {
        let first = Self.request("p1", tool: nil), second = Self.request("p2", tool: nil)
        var draft = QuestionDraft(requests: [first, second])
        var typed = 0
        let binding = Binding(get: { draft }, set: { draft = $0 })
        func field(_ question: Int) -> Binding<String> {
            QuestionBlock.field(binding, question: question, get: { $0.otherText(question: $1) },
                                set: { $0.setOther($2, question: $1) }, typed: { typed += 1 })
        }
        let gone = field(0), moved = field(1)
        draft = draft.reconciled(with: [second])
        gone.wrappedValue = "late"
        #expect(gone.wrappedValue.isEmpty)
        #expect(typed == 0)
        moved.wrappedValue = "mine"
        #expect(moved.wrappedValue == "mine")
        #expect(draft.otherText(question: 0) == "mine")
        #expect(typed == 1)
    }

    /// "Question 3 of 4" only when the card joins requests; one request's card reads as ever.
    @Test func progressShowsOnlyOnAJoinedCard() {
        let first = Self.request("p1", tool: nil), second = Self.request("p2", tool: nil)
        var joined = QuestionDraft(requests: [first, second])
        joined.next()
        #expect(QuestionBlock.progress(joined) == "Question 2 of 2")
        #expect(QuestionBlock.progress(QuestionDraft(requests: [first])) == nil)
    }

    /// A pending question without a tool id (its call can't be matched) hides the turn's unanswered calls even with no
    /// turn running (a catching-up session): never a "Not answered" record above its own live card.
    @Test func anUntrackedRequestHidesTheUnansweredCall() {
        let rows = [C.prompt("u0"), C.reply("r0"), Self.ask("k")]
        let request = Self.request("p", tool: nil)
        #expect(PendingQuestionInsertion.rows(rows, pending: [request], isTurnActive: false)
            == [C.prompt("u0"), C.reply("r0"), .pendingQuestion(PendingQuestion(request: request))])
    }

    /// An approval is a row like a question (#941), but its tool call stays: the call's own row carries the mark.
    @Test func anApprovalIsARowAndItsCallStays() {
        let call = TranscriptRow.tool(ToolRow(id: "b", name: "Bash", input: .object([:]), result: nil, children: []))
        let rows = [C.prompt("u0"), call, Self.todos]
        #expect(PendingQuestionInsertion.rows(rows, pending: [Self.approval], isTurnActive: true)
            == rows + [.pendingQuestion(PendingQuestion(request: Self.approval))])
        #expect(PendingQuestion(request: Self.approval).id == "pending-question-a")
    }

    /// Spawn approvals and the merge queue's (#1592) follow the requests, oldest first, each its own row (#941).
    @Test func spawnAndMergeApprovalsAreRowsAfterTheRequests() {
        let merge = MergeQueueFixtures.consent()
        let rows = [C.prompt("u0")]
        let spawn = PendingSpawnPlan(sessionID: SessionID(host: HostID(rawValue: "h"), local: "p"), sessionName: "epic", plan: SpawnPlan(
            id: "s1", summary: "", items: [SpawnPlanItem(id: "i", title: "go", purpose: "")], requestedAt: Date(timeIntervalSince1970: 0)))
        let out = PendingQuestionInsertion.rows(rows, pending: [Self.approval], spawns: [spawn], merge: merge, isTurnActive: true)
        #expect(out == rows + [
            .pendingQuestion(PendingQuestion(request: Self.approval)),
            .pendingQuestion(PendingQuestion(spawn: spawn)),
            .pendingQuestion(PendingQuestion(merge: merge)),
        ])
        #expect(PendingQuestionInsertion.shortcutOwner(requests: [], spawns: [spawn], merge: merge) == "pending-spawn-s1")
        #expect(PendingQuestionInsertion.shortcutOwner(requests: [], spawns: [], merge: merge) == PendingQuestion(merge: merge).id)
        #expect(out.dropFirst().map(\.id) == ["pending-question-a", "pending-spawn-s1", "pending-merge-\(merge.id)"])
    }

    /// Projects asked for (#1732) stand between the two; one that is being added waits for nobody, so it has no keys.
    @MainActor @Test func projectRequestsAreRowsBetweenSpawnsAndTheMergeQueue() {
        let merge = MergeQueueFixtures.consent()
        let project = ProjectRequestModelTests.pending(.folder)
        let out = PendingQuestionInsertion.rows([C.prompt("u0")], pending: [Self.approval], projects: [project], merge: merge, isTurnActive: true)
        #expect(out.dropFirst().map(\.id) == ["pending-question-a", "pending-project-r", "pending-merge-\(merge.id)"])
        #expect(PendingQuestionInsertion.shortcutOwner(requests: [], spawns: [], projects: [project], merge: merge) == "pending-project-r")
        #expect(PendingQuestionInsertion.shortcutOwner(requests: [Self.approval], spawns: [], projects: [project]) == nil)
        let working = ProjectRequestModelTests.pending(.folder, state: .working)
        #expect(PendingQuestionInsertion.shortcutOwner(requests: [], spawns: [], projects: [working], merge: merge) == PendingQuestion(merge: merge).id)
    }

    /// Answered, the call shows again (its record), right where it was; while the answer is on its way (turn running, no
    /// result yet) it stays hidden, so no "Not answered" flashes.
    @Test func theCallComesBackWithItsResult() {
        let answered = Self.ask("k", result: QuestionRecordTests.result("ok", answers: [QuestionAnswer(question: "Where?", answer: "Pinned")]))
        let rows = [C.prompt("u0"), answered]
        #expect(PendingQuestionInsertion.rows(rows, pending: [], isTurnActive: true) == rows)
        let waiting = [C.prompt("u0"), Self.ask("k")]
        #expect(PendingQuestionInsertion.rows(waiting, pending: [], isTurnActive: true) == [C.prompt("u0")])
        // The turn over without a result: the call shows (as Not answered).
        #expect(PendingQuestionInsertion.rows(waiting, pending: [], isTurnActive: false) == waiting)
    }

    /// An older turn's unanswered call is history: never hidden by a later turn.
    @Test func anOlderTurnsCallStays() {
        let rows = [C.prompt("u0"), Self.ask("old"), C.footer, C.prompt("u1"), C.reply("r1")]
        #expect(PendingQuestionInsertion.rows(rows, pending: [], isTurnActive: true) == rows)
    }

    /// Every pending question shares one card (#1703), with or without its call loaded, after the approvals
    /// whatever their order; its row keeps its id as requests come and go (the card is never rebuilt under the person).
    @Test func pendingQuestionsShareOneCard() {
        let rows = [C.prompt("u0")]
        let first = Self.request("p1", tool: nil)
        let second = Self.request("p2", tool: "missing")
        let out = PendingQuestionInsertion.rows(rows, pending: [first, Self.approval, second], isTurnActive: true)
        #expect(out == rows + [.pendingQuestion(PendingQuestion(request: Self.approval)), .pendingQuestion(PendingQuestion(questions: [first, second]))])
        let alone = PendingQuestionInsertion.rows(rows, pending: [second], isTurnActive: true)
        #expect(alone.last?.id == out.last?.id)
    }

    /// Scripted: the output equals the reference and the table's patch from the hint equals comparing every item, as a
    /// question arrives under a task card, is answered and the turn goes on.
    @Test func theChangeHintHoldsAsAQuestionComesAndGoes() {
        let insertion = PendingQuestionInsertion()
        var previous: TranscriptRows?
        var generation = 7_000_000
        var baseGeneration: Int?
        var patched = 0
        func step(_ base: [TranscriptRow], stable: Int, changed: IndexSet = [], pending: [PermissionRequest], running: Bool = true,
                  sourceLocation: SourceLocation = #_sourceLocation) {
            generation += 1
            let changes = baseGeneration.map { TranscriptRowChanges(previous: $0, stablePrefix: stable, changed: changed) }
            let rows = insertion.rows(C.base(base, generation: generation, changes: changes), pending: pending, isTurnActive: running)
            baseGeneration = generation
            #expect(Array(rows) == PendingQuestionInsertion.rows(base, pending: pending, isTurnActive: running), sourceLocation: sourceLocation)
            if let previous, let changes = rows.changes, changes.previous == previous.generation {
                for index in 0 ..< min(changes.stablePrefix, rows.count, previous.count) {
                    #expect(rows[index].id == previous[index].id, sourceLocation: sourceLocation)
                    if rows[index] != previous[index] { #expect(changes.changed.contains(index), sourceLocation: sourceLocation) }
                }
                let old = TranscriptItem.items(rows: previous, showsLoadEarlier: false)
                let new = TranscriptItem.items(rows: rows, showsLoadEarlier: false)
                let index = Dictionary(old.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
                let patch = TranscriptItemDiff.following(old, rows: rows, leading: 0) { index[$0] }
                if let patch {
                    #expect(patch.applied(to: old) == new, sourceLocation: sourceLocation)
                    patched += 1
                }
            }
            previous = rows
        }
        let request = Self.request("p", tool: "k")
        let answered = Self.ask("k", result: QuestionRecordTests.result("ok", answers: [QuestionAnswer(question: "Where?", answer: "Pinned")]))
        step([C.prompt("u0"), C.reply("r0")], stable: 0, pending: [])
        step([C.prompt("u0"), C.reply("r0"), Self.todos], stable: 2, pending: [])
        step([C.prompt("u0"), C.reply("r0"), Self.ask("k"), Self.todos], stable: 2, pending: [])
        step([C.prompt("u0"), C.reply("r0"), Self.ask("k"), Self.todos], stable: 4, pending: [request])
        step([C.prompt("u0"), C.reply("r0"), Self.ask("k"), Self.todos], stable: 4, pending: [request])
        step([C.prompt("u0"), C.reply("r0"), Self.ask("k"), Self.todos], stable: 4, pending: [])
        step([C.prompt("u0"), C.reply("r0"), answered, Self.todos], stable: 3, changed: [2], pending: [])
        step([C.prompt("u0"), C.reply("r0"), answered, C.reply("r1"), Self.todos], stable: 3, pending: [])
        step([C.prompt("u0"), C.reply("r0"), answered, C.reply("r1"), C.footer], stable: 4, pending: [], running: false)
        #expect(patched >= 5)
    }

    /// The same base and requests again is the same output (a body re-run for something else).
    @Test func theSameInputIsTheSameOutput() {
        let insertion = PendingQuestionInsertion()
        let base = C.base([C.prompt("u0"), Self.ask("k")], generation: 7_100_001, changes: nil)
        let request = Self.request("p", tool: "k")
        let first = insertion.rows(base, pending: [request], isTurnActive: true)
        let again = insertion.rows(base, pending: [request], isTurnActive: true)
        #expect(again.generation == first.generation)
        let other = insertion.rows(base, pending: [], isTurnActive: true)
        #expect(other.generation != first.generation)
    }

    /// A request arriving (or answered) while the base stays the same still hands out a hint (no full reload): about the
    /// last output, stable up to where the two depart, nothing in that prefix changed.
    @Test func cardsChangingOverTheSameBaseKeepTheHint() throws {
        let insertion = PendingQuestionInsertion()
        let base = C.base([C.prompt("u0"), C.reply("r0"), Self.ask("k")], generation: 7_200_001, changes: nil)
        let request = Self.request("p", tool: "k")
        let before = insertion.rows(base, pending: [], isTurnActive: false)
        let asked = insertion.rows(base, pending: [request], isTurnActive: false)
        let changes = try #require(asked.changes)
        #expect(changes.previous == before.generation)
        #expect(changes.stablePrefix == 2 && changes.changed.isEmpty)
        let gone = insertion.rows(base, pending: [], isTurnActive: false)
        let back = try #require(gone.changes)
        #expect(back.previous == asked.generation)
        #expect(back.stablePrefix == 2 && back.changed.isEmpty)
        #expect(Array(gone) == Array(base))
    }
}

/// #939: scrolled away from a pending question, the Latest pill says it needs the person.
@MainActor @Suite(.timeLimit(.minutes(1))) struct JumpPillNeedsInputTests {
    typealias C = TodoCardInsertionTests

    @Test func aPendingCardAtTheEndNeedsInput() {
        let request = PendingQuestionInsertionTests.request("p", tool: nil)
        let rows = TranscriptRows([C.prompt("u0"), .pendingQuestion(PendingQuestion(request: request))])
        #expect(JumpPillState.needsInput(in: rows))
        #expect(!JumpPillState.needsInput(in: TranscriptRows([C.prompt("u0")])))
        #expect(!JumpPillState.needsInput(in: TranscriptRows([])))
    }

    /// Needs input wins over the count; the card itself is no new output.
    @Test func theLabelPrefersNeedsInput() {
        #expect(JumpPillState.content(unseen: 3, needsInput: true) == .needsInput)
        #expect(JumpPillState.content(unseen: 3, needsInput: false) == .unseen(3))
        #expect(JumpPillState.content(unseen: 0, needsInput: false) == .latest)
        let request = PendingQuestionInsertionTests.request("p", tool: nil)
        #expect(!JumpPillState.counts(.pendingQuestion(PendingQuestion(request: request))))
    }
}
