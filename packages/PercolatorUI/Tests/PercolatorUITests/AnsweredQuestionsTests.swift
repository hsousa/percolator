import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// A finished `AskUserQuestion` row (#407, #939): its record pairs the call's questions with
/// `ToolResult.questionAnswers`; any other tool, or a success without answers, keeps the plain tool line.
@Suite(.timeLimit(.minutes(1))) struct AnsweredQuestionsTests {
    static let input: JSONValue = .object(["questions": .array([
        .object(["question": .string("Layout?"), "header": .string("Card layout")]),
        .object(["question": .string("Color?")]),
    ])])

    static func row(name: String = "AskUserQuestion", input: JSONValue = input, answers: [QuestionAnswer]?, isError: Bool = false) -> ToolRow {
        let result = ToolResult(toolUseID: "k", content: "answered", isError: isError, truncated: false, questionAnswers: answers)
        return ToolRow(id: "k", name: name, input: input, result: result, children: [])
    }

    /// Answers the call never asked, or an odd input, still show: just without a header or options.
    @Test func answersPairWithTheirQuestionsHeaders() throws {
        let answers = [
            QuestionAnswer(question: "Layout?", answer: "Stacked", notes: "tight", preview: "[A]"),
            QuestionAnswer(question: "Unasked?", answer: "x"),
        ]
        let record = try #require(QuestionRecord.make(for: Self.row(answers: answers)))
        #expect(record.entries.map(\.header) == ["Card layout", nil])
        #expect(record.entries.map(\.shownAnswer) == ["Stacked", "x"])
        let odd = try #require(QuestionRecord.make(for: Self.row(input: .string("x"), answers: answers)))
        #expect(odd.entries.first?.header == nil && odd.entries.first?.options.isEmpty == true)
    }

    @Test func otherRowsHaveNoRecord() {
        let answers = [QuestionAnswer(question: "Layout?", answer: "Stacked")]
        #expect(QuestionRecord.make(for: Self.row(name: "Bash", answers: answers)) == nil)
        #expect(QuestionRecord.make(for: Self.row(answers: nil)) == nil)
    }

    /// A record is a card in the transcript's spacing; a success without answers is a work line (#660).
    @Test func theRecordIsACardAndAnAnswerlessCallIsWork() {
        #expect(TranscriptGap.kind(of: .tool(Self.row(answers: [QuestionAnswer(question: "Layout?", answer: "Stacked")]))) == .card)
        let open = ToolRow(id: "k", name: "AskUserQuestion", input: Self.input, result: nil, children: [])
        #expect(TranscriptGap.kind(of: .tool(open)) == .card)
        #expect(TranscriptGap.kind(of: .tool(Self.row(answers: nil))) == .work)
    }
}
