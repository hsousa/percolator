import Foundation
import Testing
@testable import PercolatorProtocol

/// 80 (#407): `QuestionOption.preview`, `PermissionDecision.answers([QuestionAnswer])` (replaces `answer`) and
/// `ToolResult.questionAnswers`. Optional fields tolerant: malformed decodes as nil, the enclosing value kept.
@Suite(.timeLimit(.minutes(1))) struct QuestionAnswerWireTests {
    static let full = QuestionAnswer(question: "Tea?", answer: "Tea", notes: "hot", preview: "cup")
    static let base = #""toolUseID":"t","content":"c","isError":false,"truncated":false"#

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ raw: String) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: Data(raw.utf8))
    }

    @Test func answersDecisionHasAPinnedShape() throws {
        #expect(try json(PermissionDecision.answers([Self.full]))
            == #"{"answers":{"_0":[{"answer":"Tea","notes":"hot","preview":"cup","question":"Tea?"}]}}"#)
        let bare = PermissionDecision.answers([QuestionAnswer(question: "q", answer: "a")])
        #expect(try json(bare) == #"{"answers":{"_0":[{"answer":"a","question":"q"}]}}"#)
        for decision in [PermissionDecision.answers([Self.full]), bare] {
            #expect(try decode(PermissionDecision.self, json(decision)) == decision)
        }
    }

    @Test func theOldAnswerCaseNoLongerDecodes() {
        #expect(throws: (any Error).self) { try decode(PermissionDecision.self, #"{"answer":{"_0":{"q":"a"}}}"#) }
    }

    @Test func optionPreviewRoundTripsAndIsTolerant() throws {
        let option = QuestionOption(label: "A", description: "d", preview: "```\nx\n```")
        #expect(try decode(QuestionOption.self, json(option)) == option)
        #expect(try json(QuestionOption(label: "A", description: nil)) == #"{"label":"A"}"#)
        #expect(try decode(QuestionOption.self, #"{"label":"A","preview":5}"#) == QuestionOption(label: "A", description: nil))
        #expect(try decode(QuestionOption.self, #"{"label":"A","description":"d"}"#).preview == nil)
    }

    @Test func toolResultQuestionAnswersRoundTripAndAbsentLeavesTheKeyOut() throws {
        let result = ToolResult(toolUseID: "t", content: "c", isError: false, truncated: false, questionAnswers: [Self.full])
        #expect(try decode(ToolResult.self, json(result)) == result)
        #expect(try json(ToolResult(toolUseID: "t", content: "c", isError: false, truncated: false))
            == #"{"content":"c","isError":false,"toolUseID":"t","truncated":false}"#)
    }

    @Test func malformedOrEmptyQuestionAnswersDecodeAsNilAndKeepTheResult() throws {
        for bad in [#""x""#, "5", #"[{"question":"q"}]"#, #"[{"question":1,"answer":"a"}]"#, "[]", "null"] {
            let result = try decode(ToolResult.self, "{\(Self.base),\"questionAnswers\":\(bad)}")
            #expect(result.questionAnswers == nil, "\(bad)")
            #expect(result.content == "c")
        }
    }

    @Test func questionAnswersPastTheLimitAreCutAndBadOptionalFieldsDropped() throws {
        let many = Array(repeating: QuestionAnswer(question: "q", answer: "a"), count: QuestionAnswer.maxCount + 3)
        let result = ToolResult(toolUseID: "t", content: "c", isError: false, truncated: false, questionAnswers: many)
        #expect(try decode(ToolResult.self, json(result)).questionAnswers?.count == QuestionAnswer.maxCount)
        let odd = try decode(ToolResult.self, "{\(Self.base),\"questionAnswers\":[{\"question\":\"q\",\"answer\":\"a\",\"notes\":3,\"preview\":[]}]}")
        #expect(odd.questionAnswers == [QuestionAnswer(question: "q", answer: "a")])
    }
}
