import Foundation
import Testing
@testable import PercolatorProtocol

/// Tool results on demand (#1704): the marker a window sends in a larger result's place, and the request for the rest.
@Suite(.timeLimit(.minutes(1))) struct ToolResultsWireTests {
    static let agent = AgentID(host: HostID(rawValue: "studio"), local: "a1")

    func json(_ value: some Encodable) throws -> String { String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self) }
    func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: Data(json.utf8))
    }
    static func result(bytes: Int, isError: Bool = false) -> ToolResult {
        ToolResult(toolUseID: "t", content: String(repeating: "x", count: bytes), isError: isError, truncated: true, omittedBytes: 4)
    }

    @Test func aMarkerKeepsTheCallAndWhetherItFailedOnly() throws {
        let marker = Self.result(bytes: 5000, isError: true).markedLeftOut
        #expect(try json(marker) == #"{"content":"","isError":true,"leftOut":true,"toolUseID":"t","truncated":false}"#)
        #expect(try decode(ToolResult.self, json(marker)) == marker)
    }

    @Test(arguments: ["false", "null", "7", #""yes""#]) func onlyTrueIsKept(value: String) throws {
        let result = try decode(ToolResult.self, #"{"content":"c","isError":false,"leftOut":\#(value),"toolUseID":"t","truncated":false}"#)
        #expect(result.leftOut == nil && result.content == "c")
    }

    @Test func aFailedLoadStaysInMemory() throws {
        var marker = Self.result(bytes: 5000).markedLeftOut
        marker.loadProblem = .failed
        #expect(try !json(marker).contains("loadProblem"))
        #expect(try decode(ToolResult.self, json(marker)).loadProblem == nil)
    }

    @Test func smallResultsAnswersAndMarkersAreNeverLeftOut() {
        #expect(!Self.result(bytes: ToolResult.alwaysWholeBytes).canBeLeftOut)
        #expect(Self.result(bytes: ToolResult.alwaysWholeBytes + 1).canBeLeftOut)
        var answered = Self.result(bytes: 5000)
        answered.questionAnswers = [QuestionAnswer(question: "q", answer: "a")]
        #expect(!answered.canBeLeftOut)
        #expect(!Self.result(bytes: 5000).markedLeftOut.canBeLeftOut)
        let picture = ToolResultImage(mimeType: "image/png", data: Data(count: 5000), width: 1, height: 1)
        #expect(ToolResult(toolUseID: "t", content: "", isError: false, truncated: false, images: [picture]).canBeLeftOut)
    }

    @Test func requestAndAnswerGoldens() throws {
        let request = Envelope.request(id: 5, .agentToolResults(AgentToolResultsParams(agentID: Self.agent, toolUseIDs: ["t", "u"])))
        #expect(try json(request) == #"{"id":5,"method":"agent.toolResults","params":{"agentID":"studio:a1","toolUseIDs":["t","u"]},"type":"req"}"#)
        #expect(try decode(Envelope.self, json(request)) == request)
        let response = Envelope.response(id: 5, .toolResults(AgentToolResults(results: [Self.result(bytes: 2)], remaining: ["u"])))
        #expect(try decode(Envelope.self, json(response)) == response)
        #expect(try decode(AgentToolResults.self, #"{"results":[]}"#) == AgentToolResults(results: []))
    }

    @Test func whetherAPageLeavesResultsOutIsNotOnTheWire() throws {
        var params = AgentHistoryParams(agentID: Self.agent, before: 4, limit: 2)
        params.leavesOutResults = true
        #expect(try json(params) == #"{"agentID":"studio:a1","before":4,"limit":2}"#)
        #expect(try !decode(AgentHistoryParams.self, json(params)).leavesOutResults)
    }

    @Test func generatedImagesAreKnownByTheirCall() {
        for name in ["ImageGeneration", "imageGeneration", "image_generation"] {
            #expect(ToolUse(id: "t", name: name, input: .object([:])).generatesImage)
        }
        #expect(!ToolUse(id: "t", name: "Bash", input: .object([:])).generatesImage)
    }

    @Test func theRequestNeedsA266Daemon() {
        #expect(ProtocolFeature.all.first { $0.method == "agent.toolResults" }?.since == 266)
    }
}
