import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct QuestionAnswerTests {
    static let questions = [
        UserQuestion(question: "Which db?", header: nil, options: [QuestionOption(label: "SQLite", description: nil), QuestionOption(label: "Postgres", description: nil)], multiSelect: false),
        UserQuestion(
            question: "Which features?", header: nil,
            options: ["A", "B", "C"].map { QuestionOption(label: $0, description: nil) }, multiSelect: true
        ),
    ]

    /// `.answers` for `questions`, in their order, no notes or previews.
    static func answers(_ byQuestion: [String: String]) -> PermissionDecision {
        .answers(questions.map { QuestionAnswer(question: $0.question, answer: byQuestion[$0.question] ?? "") })
    }

    @Test func incompleteDraftGivesNoDecision() {
        var draft = QuestionDraft(questions: Self.questions)
        draft.toggle(option: 1, question: 0)
        #expect(draft.decision() == nil)
        #expect(!draft.isComplete)
    }

    @Test func multiSelectJoinsLabelsInOptionOrder() {
        var draft = QuestionDraft(questions: Self.questions)
        draft.toggle(option: 1, question: 0)
        draft.toggle(option: 2, question: 1)
        draft.toggle(option: 0, question: 1)
        #expect(draft.decision() == Self.answers(["Which db?": "Postgres", "Which features?": "A, C"]))
    }

    @Test func singleSelectReplacesAndToggleOffClears() {
        var draft = QuestionDraft(questions: Self.questions)
        draft.toggle(option: 0, question: 0)
        draft.toggle(option: 1, question: 0)
        #expect(!draft.isSelected(option: 0, question: 0))
        #expect(draft.isSelected(option: 1, question: 0))
        draft.toggle(option: 1, question: 0)
        #expect(!draft.isAnswered(question: 0))
    }

    @Test func pagingIsBoundedAndKeepsAnswers() {
        var draft = QuestionDraft(questions: Self.questions)
        #expect(draft.isFirst && !draft.isLast)
        #expect(draft.progress == "1 of 2")
        draft.previous()
        #expect(draft.page == 0)
        draft.toggle(option: 1, question: 0)
        draft.next()
        #expect(draft.page == 1 && draft.isLast)
        draft.next()
        #expect(draft.page == 1)
        draft.previous()
        #expect(draft.isSelected(option: 1, question: 0))
    }

    @Test func singleQuestionHasNoProgress() {
        let draft = QuestionDraft(questions: [Self.questions[0]])
        #expect(draft.progress == nil)
        #expect(draft.isFirst && draft.isLast)
    }

    @Test func currentAnsweredGatesNext() {
        var draft = QuestionDraft(questions: Self.questions)
        #expect(!draft.currentAnswered)
        draft.toggle(option: 0, question: 0)
        #expect(draft.currentAnswered)
    }

    @Test func otherTextAnswersSingleSelectAndReplacesOption() {
        var draft = QuestionDraft(questions: Self.questions)
        draft.toggle(option: 0, question: 0)
        draft.setOther("MySQL", question: 0)
        #expect(!draft.isSelected(option: 0, question: 0))
        draft.toggle(option: 1, question: 0)
        #expect(draft.other[0] == nil || draft.other[0] == "")
        draft.setOther("  MySQL \n", question: 0)
        draft.toggle(option: 0, question: 1)
        #expect(draft.decision() == Self.answers(["Which db?": "MySQL", "Which features?": "A"]))
    }

    @Test func otherTextAddsToMultiSelect() {
        var draft = QuestionDraft(questions: Self.questions)
        draft.toggle(option: 0, question: 0)
        draft.toggle(option: 2, question: 1)
        draft.setOther("D", question: 1)
        #expect(draft.isSelected(option: 2, question: 1))
        #expect(draft.decision() == Self.answers(["Which db?": "SQLite", "Which features?": "C, D"]))
    }

    @Test func blankOtherIsNotAnAnswer() {
        var draft = QuestionDraft(questions: Self.questions)
        draft.setOther("  \n ", question: 0)
        #expect(!draft.isAnswered(question: 0))
        draft.toggle(option: 0, question: 0)
        draft.setOther("   ", question: 0)
        #expect(draft.isSelected(option: 0, question: 0))
    }

    @Test func outOfRangeInputIsIgnored() {
        var draft = QuestionDraft(questions: Self.questions)
        draft.toggle(option: 9, question: 0)
        draft.toggle(option: 0, question: 7)
        draft.setOther("x", question: 7)
        #expect(!draft.isAnswered(question: 0))
        #expect(!draft.isSelected(option: 0, question: 7))
        #expect(!draft.isAnswered(question: 7))
    }

    @Test func emptyQuestionListIsNeverComplete() {
        let draft = QuestionDraft(questions: [])
        #expect(draft.decision() == nil)
        #expect(!draft.isComplete)
    }

    @Test func skipIsADenyWithAMessage() {
        #expect(QuestionDraft.skipDecision == .deny(message: "The user skipped this question"))
    }

    @Test func recommendedIsMarkedByLabelSuffix() {
        #expect(QuestionDraft.isRecommended("SQLite (Recommended)"))
        #expect(!QuestionDraft.isRecommended("SQLite"))
        #expect(!QuestionDraft.isRecommended("(Recommended) first"))
        #expect(QuestionDraft.displayLabel("SQLite (Recommended)") == "SQLite")
        #expect(QuestionDraft.displayLabel("SQLite") == "SQLite")
    }

    @Test func answerKeepsTheRecommendedSuffix() {
        let questions = [UserQuestion(question: "Q", header: nil, options: [QuestionOption(label: "X (Recommended)", description: nil)], multiSelect: false)]
        var draft = QuestionDraft(questions: questions)
        draft.toggle(option: 0, question: 0)
        #expect(draft.decision() == .answers([QuestionAnswer(question: "Q", answer: "X (Recommended)")]))
    }
}
