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

    @Test func theCardIsEstimatedTallerThanAToolLineAndGrowsWithItsParts() {
        func estimate(_ answers: [QuestionAnswer], _ width: Double = 700) -> Double {
            RowHeightEstimator.height(for: .row(.tool(Self.row(answers: answers))), width: width)
        }
        let bare = estimate([QuestionAnswer(question: "Layout?", answer: "Stacked")])
        let withNotes = estimate([QuestionAnswer(question: "Layout?", answer: "Stacked", notes: "tight")])
        let withPreview = estimate([QuestionAnswer(question: "Layout?", answer: "Stacked", preview: "[A]")])
        let two = estimate([QuestionAnswer(question: "Layout?", answer: "Stacked"), QuestionAnswer(question: "Color?", answer: "Blue")])
        #expect(bare > RowHeightEstimator.toolLineHeight)
        #expect(withNotes > bare)
        #expect(withPreview == bare + AnsweredQuestionsMetrics.previewToggleHeight + Double(Spacing.xs))
        #expect(two > bare)
        let long = [QuestionAnswer(question: String(repeating: "word ", count: 60), answer: "Stacked")]
        #expect(estimate(long, 300) > estimate(long, 1200))
        // A question row still waiting for its answer is a plain tool line.
        #expect(RowHeightEstimator.height(for: .row(.tool(Self.row(answers: nil))), width: 700) == RowHeightEstimator.toolLineHeight)
    }

    /// A card keeps a message's insets; the question row before it is answered is a compact tool line (#660).
    @Test func theCardSitsOnTheStandardInsets() {
        let answered = TranscriptItem.row(.tool(Self.row(answers: [QuestionAnswer(question: "Layout?", answer: "Stacked")])))
        #expect(TranscriptRowInsets.vertical(for: answered) == TranscriptRowInsets.standard)
        #expect(TranscriptRowInsets.vertical(for: .row(.tool(Self.row(answers: nil)))) == TranscriptRowInsets.compact)
    }

    @Test func aHugePreviewDoesNotChangeTheCollapsedEstimate() {
        func estimate(_ preview: String) -> Double {
            RowHeightEstimator.height(for: .row(.tool(Self.row(answers: [QuestionAnswer(question: "Q", answer: "A", preview: preview)]))), width: 700)
        }
        #expect(estimate("x") == estimate(String(repeating: "line\n", count: 500)))
    }
}
