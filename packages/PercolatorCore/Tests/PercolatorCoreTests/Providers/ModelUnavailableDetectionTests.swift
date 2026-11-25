import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorCore

/// A provider's "model not found" refusal maps to `ProviderOutput.modelUnavailable`, right before the turn's result;
/// nothing else does (#814).
@Suite(.timeLimit(.minutes(1))) struct ModelUnavailableDetectionTests {
    private func isModelUnavailable(_ output: ProviderOutput) -> Bool {
        if case .modelUnavailable = output { true } else { false }
    }

    private func decode(_ lines: [String]) -> [ProviderOutput] {
        var adapter = ClaudeAdapter()
        return lines.flatMap { adapter.decode(Data($0.utf8)) }
    }

    // MARK: Claude

    @Test func claudesRecordedRefusalMapsOnceBeforeTheResult() throws {
        let outputs = try ClaudeFixtures.decode("model-not-found")
        let index = try #require(outputs.firstIndex(where: isModelUnavailable))
        #expect(outputs.filter(isModelUnavailable).count == 1)
        guard case let .event(.turnCompleted(result)) = outputs[index + 1] else {
            Issue.record("expected the turn's result right after, got \(outputs[index + 1])"); return
        }
        #expect(result.isError)
    }

    @Test func claudesRecordedRefusalIsFullyUnderstood() throws {
        let outputs = try ClaudeFixtures.decode("model-not-found")
        #expect(!outputs.contains { if case .event(.unrecognized) = $0 { true } else { false } })
    }

    @Test func aResultWith404NotFoundAloneMaps() {
        let outputs = decode([
            #"{"type":"result","subtype":"success","is_error":true,"api_error_status":404,"api_error_type":"not_found_error","result":"x"}"#,
        ])
        #expect(outputs.filter(isModelUnavailable).count == 1)
    }

    @Test func theAssistantErrorAloneMapsAtTheResult() {
        let outputs = decode([
            #"{"type":"assistant","message":{"model":"<synthetic>","role":"assistant","content":[{"type":"text","text":"x"}]},"error":"model_not_found"}"#,
            #"{"type":"result","subtype":"success","is_error":true,"result":"x"}"#,
        ])
        #expect(outputs.filter(isModelUnavailable).count == 1)
        #expect(isModelUnavailable(outputs[outputs.count - 2]))
    }

    @Test(arguments: [
        #"{"type":"result","subtype":"success","is_error":true,"api_error_status":429,"api_error_type":"rate_limit_error","result":"x"}"#,
        #"{"type":"result","subtype":"success","is_error":true,"api_error_status":401,"api_error_type":"authentication_error","result":"x"}"#,
        #"{"type":"result","subtype":"success","is_error":true,"api_error_status":500,"api_error_type":"api_error","result":"x"}"#,
        #"{"type":"result","subtype":"success","is_error":true,"api_error_status":404,"api_error_type":"api_error","result":"x"}"#,
        #"{"type":"result","subtype":"error_during_execution","is_error":true,"result":"There's an issue with the selected model"}"#,
        #"{"type":"result","subtype":"success","is_error":false,"api_error_status":404,"api_error_type":"not_found_error","result":"x"}"#,
    ])
    func anotherErrorNeverMaps(result: String) {
        #expect(!decode([result]).contains(where: isModelUnavailable))
    }

    @Test func anAssistantErrorOfAnotherKindNeverMaps() {
        let outputs = decode([
            #"{"type":"assistant","message":{"model":"<synthetic>","role":"assistant","content":[{"type":"text","text":"x"}]},"error":"rate_limit"}"#,
            #"{"type":"result","subtype":"success","is_error":true,"result":"x"}"#,
        ])
        #expect(!outputs.contains(where: isModelUnavailable))
    }

    @Test func aSubagentsModelErrorNeverMaps() {
        let outputs = decode([
            #"{"type":"assistant","parent_tool_use_id":"toolu_1","message":{"model":"<synthetic>","role":"assistant","content":[{"type":"text","text":"x"}]},"error":"model_not_found"}"#,
            #"{"type":"result","subtype":"success","is_error":false,"result":"done"}"#,
        ])
        #expect(!outputs.contains(where: isModelUnavailable))
    }

    @Test func theSignalDoesNotCarryIntoTheNextTurn() {
        var adapter = ClaudeAdapter()
        let lines = [
            #"{"type":"assistant","message":{"model":"<synthetic>","role":"assistant","content":[{"type":"text","text":"x"}]},"error":"model_not_found"}"#,
            #"{"type":"result","subtype":"success","is_error":true,"result":"x"}"#,
        ]
        _ = lines.flatMap { adapter.decode(Data($0.utf8)) }
        let next = adapter.decode(Data(#"{"type":"result","subtype":"success","is_error":true,"result":"overloaded"}"#.utf8))
        #expect(!next.contains(where: isModelUnavailable))
    }

    // MARK: Codex

    private func codexTurn(error: String) -> [ProviderOutput] {
        var connection = CodexConnection()
        _ = connection.decode(line: Data(#"{"method":"turn/started","params":{"threadId":"t","turn":{"id":"u","items":[],"status":"inProgress"}}}"#.utf8))
        return connection.decode(line: Data(
            #"{"method":"turn/completed","params":{"threadId":"t","turn":{"id":"u","items":[],"status":"failed","error":\#(error)}}}"#.utf8
        ))
    }

    @Test func codexsModelNotFoundMapsBeforeTheResult() {
        let outputs = codexTurn(error: #"{"message":"model not found","codexErrorInfo":"modelNotFound"}"#)
        #expect(outputs.filter(isModelUnavailable).count == 1)
        #expect(isModelUnavailable(outputs[outputs.count - 2]))
    }

    @Test func codexsModelNotFoundFromAnEarlierErrorNotificationMaps() {
        var connection = CodexConnection()
        _ = connection.decode(line: Data(#"{"method":"turn/started","params":{"threadId":"t","turn":{"id":"u","items":[],"status":"inProgress"}}}"#.utf8))
        _ = connection.decode(line: Data(
            #"{"method":"error","params":{"willRetry":false,"error":{"message":"model not found","codexErrorInfo":"modelNotFound"}}}"#.utf8
        ))
        let outputs = connection.decode(line: Data(
            #"{"method":"turn/completed","params":{"threadId":"t","turn":{"id":"u","items":[],"status":"failed","error":null}}}"#.utf8
        ))
        #expect(outputs.filter(isModelUnavailable).count == 1)
    }

    @Test(arguments: [
        #"{"message":"limit","codexErrorInfo":"usageLimitExceeded"}"#,
        #"{"message":"no","codexErrorInfo":"unauthorized"}"#,
        #"{"message":"busy","codexErrorInfo":"serverOverloaded"}"#,
        #"{"message":"plain"}"#,
    ])
    func codexsOtherErrorsNeverMap(error: String) {
        #expect(!codexTurn(error: error).contains(where: isModelUnavailable))
    }
}
