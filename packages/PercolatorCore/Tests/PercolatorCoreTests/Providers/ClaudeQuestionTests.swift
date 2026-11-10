import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `AskUserQuestion` previews and notes (#407): options carry `preview`; `.answers` goes out as Claude's `answers` +
/// `annotations`; the tool result's `tool_use_result` (live) / `toolUseResult` (transcript) comes back as
/// `ToolResult.questionAnswers`. Recorded in `ask-question-preview` (`--notes`, `--transcript`).
@Suite(.timeLimit(.minutes(1))) struct ClaudeQuestionTests {
    static let question = "Which card layout do you prefer?"
    static let stacked = "+------------------------+\n| Title                  |\n| Body text and details  |\n+------------------------+"
    static let sideBySide = "+-----------+ +-----------+\n| Title     | | Title     |\n| Details   | | Details   |\n+-----------+ +-----------+"
    static let recordedAnswer = QuestionAnswer(question: question, answer: "Stacked", notes: "Keep the spacing tight", preview: stacked)

    static func events(_ outputs: [ProviderOutput]) -> [AgentEvent] {
        outputs.compactMap {
            switch $0 {
            case let .event(event): event
            case let .permission(request, _): .permissionRequested(request)
            default: nil
            }
        }
    }

    static func results(_ outputs: [ProviderOutput]) -> [ToolResult] {
        events(outputs).compactMap { if case let .toolResult(result) = $0 { result } else { nil } }
    }

    static func decode(_ line: String, mode: ClaudeAdapter.Mode) -> [ToolResult] {
        var adapter = ClaudeAdapter(mode: mode)
        return results(adapter.decode(Data(line.utf8)))
    }

    static func json(_ data: Data) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: data)
    }

    @Test func recordedOptionsCarryTheirPreviews() throws {
        let request = try #require(Self.events(try ClaudeFixtures.decode("ask-question-preview")).compactMap {
            if case let .permissionRequested(request) = $0 { request } else { nil }
        }.first)
        #expect(request.questions == [UserQuestion(
            question: Self.question, header: "Card layout",
            options: [
                QuestionOption(label: "Stacked", description: "Each card takes the full width, with content stacked vertically.", preview: Self.stacked),
                QuestionOption(label: "Side by side", description: "Cards sit in a row, with each card's content shown horizontally.", preview: Self.sideBySide),
            ],
            multiSelect: false
        )])
    }

    @Test func recordedLiveResultCarriesTheAnswerNotesAndPreview() throws {
        let results = Self.results(try ClaudeFixtures.decode("ask-question-preview"))
        #expect(results.count == 1)
        #expect(results.first?.questionAnswers == [Self.recordedAnswer])
        #expect(results.first?.content.contains("Keep the spacing tight") == true)
    }

    @Test func rebuiltTranscriptCarriesTheSameAnswers() throws {
        var conversation = Conversation()
        for event in Self.events(try ClaudeFixtures.decode("transcript-ask-question-preview", mode: .transcript)) { conversation.apply(event) }
        let toolUse = conversation.items.lazy.compactMap { item -> ToolUse? in
            guard case let .assistant(message) = item else { return nil }
            return message.blocks.lazy.compactMap { if case let .toolUse(use) = $0, use.name == "AskUserQuestion" { use } else { nil } }.first
        }.first
        let id = try #require(toolUse?.id)
        #expect(conversation.toolResults[id]?.questionAnswers == [Self.recordedAnswer])
    }

    @Test func aRecordedAnswerWithoutAnnotationsHasNoNotesOrPreview() throws {
        let results = Self.results(try ClaudeFixtures.decode("ask-question"))
        #expect(results.first?.questionAnswers == [QuestionAnswer(question: "Tea or coffee?", answer: "Tea")])
    }

    @Test func answersFollowTheQuestionOrderAndSkipUnansweredOnes() {
        let line = #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":"ok"}]},"#
            + #""tool_use_result":{"questions":[{"question":"B"},{"question":"A"},{"question":"C"}],"answers":{"A":"a","B":"b"},"#
            + #""annotations":{"A":{"notes":"n"},"C":{"notes":"x"},"B":{"preview":5}}}}"#
        #expect(Self.decode(line, mode: .stream).first?.questionAnswers == [
            QuestionAnswer(question: "B", answer: "b"), QuestionAnswer(question: "A", answer: "a", notes: "n"),
        ])
    }

    @Test func transcriptLinesReadToolUseResult() {
        let line = #"{"type":"user","uuid":"u","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":"ok"}]},"#
            + #""toolUseResult":{"questions":[{"question":"Q"}],"answers":{"Q":"yes"},"annotations":{"Q":{"notes":"n","preview":"p"}}}}"#
        #expect(Self.decode(line, mode: .transcript).first?.questionAnswers == [QuestionAnswer(question: "Q", answer: "yes", notes: "n", preview: "p")])
    }

    @Test func resultsWithoutUsableAnswersHaveNone() {
        let prefix = #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":"ok"}]},"#
        for tail in [
            #""tool_use_result":{"stdout":"x","stderr":""}}"#,
            #""tool_use_result":{"questions":[{"question":"Q"}],"answers":"Q"}}"#,
            #""tool_use_result":{"questions":[{"question":"Q"}],"answers":{"Q":5}}}"#,
            #""tool_use_result":{"questions":[{"question":"Q"}],"answers":{}}}"#,
            #""tool_use_result":"text"}"#,
            #""x":1}"#,
        ] {
            let results = Self.decode(prefix + tail, mode: .stream)
            #expect(results.count == 1, "\(tail)")
            #expect(results.first?.questionAnswers == nil, "\(tail)")
        }
    }

    @Test func answersWithoutAQuestionListFollowTheAnswerKeys() {
        let line = #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":"ok"}]},"#
            + #""tool_use_result":{"answers":{"Z":"z","A":"a"}}}"#
        #expect(Self.decode(line, mode: .stream).first?.questionAnswers?.map(\.question) == ["A", "Z"])
    }

    @Test func aLineWithSeveralToolResultsLeavesAnswersOff() {
        let line = #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"a"},"#
            + #"{"type":"tool_result","tool_use_id":"t2","content":"b"}]},"tool_use_result":{"answers":{"Q":"yes"}}}"#
        #expect(Self.decode(line, mode: .stream).map(\.questionAnswers) == [nil, nil])
    }

    @Test func hugeAnswerStringsAreCut() {
        let huge = String(repeating: "y", count: ClaudeAdapter.maxPayloadStringLength * 3)
        let line = #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":"ok"}]},"#
            + #""tool_use_result":{"answers":{"Q":"\#(huge)"},"annotations":{"Q":{"notes":"\#(huge)","preview":"\#(huge)"}}}}"#
        let answer = Self.decode(line, mode: .stream).first?.questionAnswers?.first
        #expect(answer?.answer.count == ClaudeAdapter.maxPayloadStringLength)
        #expect(answer?.notes?.count == ClaudeAdapter.maxPayloadStringLength)
        #expect(answer?.preview?.count == ClaudeAdapter.maxPayloadStringLength)
    }

    @Test func answersGoOutAsAnswersAndAnnotations() throws {
        let input: JSONValue = .object(["questions": .array([.object(["question": .string("Q1")]), .object(["question": .string("Q2")])])])
        let decision = PermissionDecision.answers([
            QuestionAnswer(question: "Q1", answer: "A", notes: "tight", preview: "box"),
            QuestionAnswer(question: "Q2", answer: "B, mine"),
        ])
        let response = try Self.json(ClaudeAdapter.permissionResponse(requestID: "r", decision: decision, input: input))
        let body = response["response"]?["response"]
        #expect(body?["behavior"]?.stringValue == "allow")
        #expect(body?["updatedInput"]?["questions"] == input["questions"])
        #expect(body?["updatedInput"]?["answers"] == .object(["Q1": .string("A"), "Q2": .string("B, mine")]))
        #expect(body?["updatedInput"]?["annotations"] == .object(["Q1": .object(["notes": .string("tight"), "preview": .string("box")])]))
    }

    @Test func answersWithoutNotesOrPreviewSendNoAnnotations() {
        let response = ClaudeAdapter.permissionResponse(
            requestID: "r2", decision: .answers([QuestionAnswer(question: "Tea or coffee?", answer: "Tea")]), input: .object(["questions": .array([])]))
        #expect(String(decoding: response, as: UTF8.self)
            == #"{"response":{"request_id":"r2","response":{"behavior":"allow","updatedInput":{"answers":{"Tea or coffee?":"Tea"},"questions":[]}},"subtype":"success"},"type":"control_response"}"# + "\n")
    }

    /// The recorder's answer (`--notes`) is the shape `permissionResponse` sends: Claude took it (the transcript echoes it).
    @Test func recordedAnswerIsTheShapeWeSend() throws {
        let lines = try ClaudeFixtures.lines("ask-question-preview").map(Self.json)
        let request = try #require(lines.first { $0["type"]?.stringValue == "control_request" })
        let sent = try Self.json(ClaudeAdapter.permissionResponse(
            requestID: "r", decision: .answers([Self.recordedAnswer]), input: request["request"]?["input"] ?? .null))
        let updated = sent["response"]?["response"]?["updatedInput"]
        let result = try #require(lines.first { $0["tool_use_result"] != nil })["tool_use_result"]
        #expect(updated?["answers"] == result?["answers"])
        #expect(updated?["annotations"] == result?["annotations"])
    }
}
