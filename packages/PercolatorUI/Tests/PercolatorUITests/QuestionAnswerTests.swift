import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite struct QuestionAnswerTests {
    static let questions = [
        UserQuestion(question: "Which db?", header: nil, options: [QuestionOption(label: "SQLite", description: nil), QuestionOption(label: "Postgres", description: nil)], multiSelect: false),
        UserQuestion(question: "Which features?", header: nil, options: [QuestionOption(label: "A", description: nil), QuestionOption(label: "B", description: nil), QuestionOption(label: "C", description: nil)], multiSelect: true),
    ]

    @Test func incompleteSelectionsGiveNoDecision() {
        #expect(QuestionAnswers.decision(questions: Self.questions, selections: [0: [1]]) == nil)
        #expect(!QuestionAnswers.isComplete(questions: Self.questions, selections: [0: [1]]))
    }

    @Test func multiSelectJoinsLabelsInOptionOrder() {
        let decision = QuestionAnswers.decision(questions: Self.questions, selections: [0: [1], 1: [2, 0]])
        #expect(decision == .answer(["Which db?": "Postgres", "Which features?": "A, C"]))
    }
}
