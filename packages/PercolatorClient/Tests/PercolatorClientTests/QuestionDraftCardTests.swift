import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #939: the inline card's draft rules: tabs, Other as the last row, the note behind "Add note".
@Suite(.timeLimit(.minutes(1))) struct QuestionDraftCardTests {
    static let questions = QuestionAnswerTests.questions

    @Test func aTabIsChosenDirectlyAndOutOfRangeIsIgnored() {
        var draft = QuestionDraft(questions: Self.questions)
        draft.show(page: 1)
        #expect(draft.page == 1)
        #expect(draft.isLast)
        draft.show(page: 5)
        draft.show(page: -1)
        #expect(draft.page == 1)
    }

    /// Other on a single-select question replaces the chosen option and answers only once it has text.
    @Test func pickingOtherOnASingleChoiceDropsTheOptionAndNeedsText() {
        var draft = QuestionDraft(questions: Self.questions)
        draft.toggle(option: 0, question: 0)
        draft.pickOther(question: 0)
        #expect(draft.isOtherChosen(question: 0))
        #expect(!draft.isSelected(option: 0, question: 0))
        #expect(!draft.isAnswered(question: 0))
        draft.setOther("  ", question: 0)
        #expect(!draft.isAnswered(question: 0))
        draft.setOther("Redis", question: 0)
        #expect(draft.isAnswered(question: 0))
        // Choosing an option again leaves Other.
        draft.pick(option: 1, question: 0)
        #expect(!draft.isOtherChosen(question: 0))
        #expect(draft.otherText(question: 0).isEmpty)
    }

    /// Typing in Other chooses it (the field is the row).
    @Test func typingChoosesOther() {
        var draft = QuestionDraft(questions: Self.questions)
        draft.setOther("Mongo", question: 0)
        #expect(draft.isOtherChosen(question: 0))
    }

    /// On multi-select, Other is one more box: picked beside options, unpicked keeps the text out of the answer.
    @Test func otherOnMultiSelectIsABox() {
        var draft = QuestionDraft(questions: Self.questions)
        draft.toggle(option: 0, question: 1)
        draft.pickOther(question: 1)
        draft.setOther("D", question: 1)
        #expect(draft.isSelected(option: 0, question: 1))
        draft.toggle(option: 0, question: 0)
        #expect(draft.decision() == QuestionAnswerTests.answers(["Which db?": "SQLite", "Which features?": "A, D"]))
        draft.pickOther(question: 1)
        #expect(!draft.isOtherChosen(question: 1))
        #expect(draft.decision() == QuestionAnswerTests.answers(["Which db?": "SQLite", "Which features?": "A"]))
        // The field going away writes back its unchanged text: that is no typing, Other stays unticked.
        draft.setOther("D", question: 1)
        #expect(!draft.isOtherChosen(question: 1))
        draft.setOther("DE", question: 1)
        #expect(draft.isOtherChosen(question: 1))
    }

    /// The note opens empty behind "Add note"; removing it drops its text from the answer.
    @Test func aNoteOpensAndIsRemoved() {
        var draft = QuestionDraft(questions: Self.questions)
        #expect(!draft.showsNotes(question: 0))
        draft.openNotes(question: 0)
        #expect(draft.showsNotes(question: 0))
        draft.setNotes("why", question: 0)
        draft.removeNotes(question: 0)
        #expect(!draft.showsNotes(question: 0))
        #expect(draft.notesText(question: 0).isEmpty)
        // A note with text shows whatever opened it (a draft restored from another window).
        draft.setNotes("again", question: 1)
        #expect(draft.showsNotes(question: 1))
    }

    /// Skip leaves the shown question only: the next one shows and the rest still go as answers.
    @Test func skipLeavesOnlyTheShownQuestion() {
        var draft = QuestionDraft(questions: Self.questions)
        draft.toggle(option: 0, question: 0)
        let done1 = draft.skip()
        #expect(!done1)
        #expect(draft.page == 1)
        #expect(draft.isSkipped(question: 0) && !draft.isAnswered(question: 0))
        #expect(draft.decision() == nil)
        draft.toggle(option: 1, question: 1)
        #expect(draft.decision() == QuestionAnswerTests.answers(["Which db?": QuestionDraft.skipMessage, "Which features?": "B"]))
    }

    /// Skipping the last question submits, unless an earlier one is still open: that one shows.
    @Test func skippingTheLastQuestionFinishesOrGoesBackToAnOpenOne() {
        var draft = QuestionDraft(questions: Self.questions)
        draft.show(page: 1)
        let done2 = draft.skip()
        #expect(!done2)
        #expect(draft.page == 0)
        draft.pick(option: 0, question: 0)
        draft.next()
        #expect(draft.currentSettled)
        let done3 = draft.skip()
        #expect(done3)
        #expect(draft.decision() == QuestionAnswerTests.answers(["Which db?": "SQLite", "Which features?": QuestionDraft.skipMessage]))
    }

    @Test func skippingEveryQuestionDeniesTheRequest() {
        var draft = QuestionDraft(questions: Self.questions)
        let done4 = draft.skip()
        #expect(!done4)
        let done5 = draft.skip()
        #expect(done5)
        #expect(draft.decision() == QuestionDraft.skipDecision)
        var single = QuestionDraft(questions: [Self.questions[0]])
        let done6 = single.skip()
        #expect(done6)
        #expect(single.decision() == QuestionDraft.skipDecision)
    }

    /// Going back and answering unskips; Other's kept text written back as its field goes away doesn't.
    @Test func answeringASkippedQuestionUnskipsIt() {
        var draft = QuestionDraft(questions: Self.questions)
        draft.setOther("Redis", question: 0)
        _ = draft.skip()
        draft.setOther("Redis", question: 0)
        #expect(draft.isSkipped(question: 0))
        draft.pickOther(question: 0)
        #expect(!draft.isSkipped(question: 0) && draft.isAnswered(question: 0))
        draft.show(page: 0)
        _ = draft.skip()
        draft.pick(option: 1, question: 0)
        #expect(!draft.isSkipped(question: 0) && draft.isSelected(option: 1, question: 0))
    }
}
