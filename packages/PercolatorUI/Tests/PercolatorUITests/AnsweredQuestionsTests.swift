import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The answered `AskUserQuestion` card (#407): entries pair the tool call's questions (headers) with
/// `ToolResult.questionAnswers`; any other row, or one without answers, keeps the plain tool line.
@Suite(.timeLimit(.minutes(1))) struct AnsweredQuestionsTests {
    static let input: JSONValue = .object(["questions": .array([
        .object(["question": .string("Layout?"), "header": .string("Card layout")]),
        .object(["question": .string("Color?")]),
    ])])

    static func row(name: String = "AskUserQuestion", input: JSONValue = input, answers: [QuestionAnswer]?, isError: Bool = false) -> ToolRow {
        let result = ToolResult(toolUseID: "k", content: "answered", isError: isError, truncated: false, questionAnswers: answers)
        return ToolRow(id: "k", name: name, input: input, result: result, children: [])
    }

    @Test func entriesPairAnswersWithTheirQuestionsHeaders() {
        let answers = [
            QuestionAnswer(question: "Layout?", answer: "Stacked", notes: "tight", preview: "[A]"),
            QuestionAnswer(question: "Color?", answer: "Blue"),
            QuestionAnswer(question: "Unasked?", answer: "x"),
        ]
        #expect(AnsweredQuestions.entries(for: Self.row(answers: answers)) == [
            AnsweredQuestions.Entry(header: "Card layout", answer: answers[0]),
            AnsweredQuestions.Entry(header: nil, answer: answers[1]),
            AnsweredQuestions.Entry(header: nil, answer: answers[2]),
        ])
    }

    @Test func otherRowsHaveNoEntries() {
        let answers = [QuestionAnswer(question: "Layout?", answer: "Stacked")]
        #expect(AnsweredQuestions.entries(for: Self.row(name: "Bash", answers: answers)) == nil)
        #expect(AnsweredQuestions.entries(for: Self.row(answers: nil)) == nil)
        #expect(AnsweredQuestions.entries(for: ToolRow(id: "k", name: "AskUserQuestion", input: Self.input, result: nil, children: [])) == nil)
        // An odd input still shows the answers, just without headers.
        #expect(AnsweredQuestions.entries(for: Self.row(input: .string("x"), answers: answers))?.first?.header == nil)
    }

    /// A card keeps a message's insets; the question row before it is answered is a compact tool line (#660).
    @Test func theCardSitsOnTheStandardInsets() {
        let answered = TranscriptItem.row(.tool(Self.row(answers: [QuestionAnswer(question: "Layout?", answer: "Stacked")])))
        #expect(TranscriptRowInsets.vertical(for: answered) == TranscriptRowInsets.standard)
        #expect(TranscriptRowInsets.vertical(for: .row(.tool(Self.row(answers: nil)))) == TranscriptRowInsets.compact)
    }

}
