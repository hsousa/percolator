import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Claude Code's `system`/`permission_denied` line (#812): auto mode's classifier denied a tool call or gave no verdict.
@Suite(.timeLimit(.minutes(1))) struct ClaudePermissionDenialTests {
    static let message = "The server-side auto mode classifier gave no verdict for Bash: another call in this response was changed after "
        + "auto mode reviewed it. Issue the Bash call again in a response of its own."

    /// The line as Claude Code 2.x wrote it in auto mode.
    static let noVerdict = #"{"type":"system","subtype":"permission_denied","decision_reason_type":"classifier","#
        + #""decision_reason":"Classifier unavailable","message":"\#(message)","session_id":"s1","tool_name":"Bash","#
        + #""tool_use_id":"toolu_01XYZ","uuid":"d1"}"#

    private func decode(_ line: String, mode: ClaudeAdapter.Mode = .stream) -> [ProviderOutput] {
        var adapter = ClaudeAdapter(mode: mode)
        return adapter.decode(Data(line.utf8))
    }

    private func notices(_ outputs: [ProviderOutput]) -> [AgentNotice] {
        outputs.compactMap { if case let .event(.notice(notice)) = $0 { notice } else { nil } }
    }

    private func isUnrecognized(_ output: ProviderOutput) -> Bool {
        if case .event(.unrecognized) = output { true } else { false }
    }

    @Test func noVerdictBecomesAWarningOnItsToolRow() {
        let outputs = decode(Self.noVerdict)
        #expect(!outputs.contains(where: isUnrecognized))
        #expect(notices(outputs) == [AgentNotice(
            id: "d1", level: .warning, text: "Bash not run: auto mode couldn't evaluate it\n\(Self.message)", toolUseID: "toolu_01XYZ"
        )])
    }

    @Test func classifierDenialSaysAutoModeBlockedIt() {
        let line = #"{"type":"system","subtype":"permission_denied","decision_reason_type":"classifier","#
            + #""decision_reason":"Destructive command","message":"Blocked: rm -rf /","tool_name":"Bash","tool_use_id":"toolu_2"}"#
        #expect(notices(decode(line)) == [AgentNotice(
            level: .warning, text: "Bash not run: auto mode blocked it\nBlocked: rm -rf /", toolUseID: "toolu_2"
        )])
    }

    /// Only the classifier's own "Classifier unavailable" (or a no-verdict message) means it couldn't decide.
    @Test(arguments: ["Resource unavailable to agent", "Writes to an unavailable share"])
    func aReasonMerelyMentioningUnavailableIsABlock(_ reason: String) {
        let line = #"{"type":"system","subtype":"permission_denied","decision_reason_type":"classifier","#
            + #""decision_reason":"\#(reason)","tool_use_id":"toolu_6"}"#
        #expect(notices(decode(line)).map(\.text) == ["Not run: auto mode blocked it\n\(reason)"])
        let upper = #"{"type":"system","subtype":"permission_denied","decision_reason_type":"classifier","#
            + #""decision_reason":"CLASSIFIER UNAVAILABLE","tool_use_id":"toolu_6"}"#
        #expect(notices(decode(upper)).map(\.text) == ["Not run: auto mode couldn't evaluate it\nCLASSIFIER UNAVAILABLE"])
    }

    @Test func unknownReasonTypeKeepsTheMessage() {
        let line = #"{"type":"system","subtype":"permission_denied","decision_reason_type":"policy","#
            + #""message":"Org policy forbids it","tool_use_id":"toolu_3"}"#
        #expect(notices(decode(line)) == [AgentNotice(
            level: .warning, text: "Not run: permission denied\nOrg policy forbids it", toolUseID: "toolu_3"
        )])
    }

    @Test func withoutAToolUseIDTheNoticeNamesTheTool() {
        let line = #"{"type":"system","subtype":"permission_denied","decision_reason_type":"classifier","#
            + #""decision_reason":"Classifier unavailable","message":"Try again","tool_name":"Bash"}"#
        #expect(notices(decode(line)) == [AgentNotice(level: .warning, text: "Bash not run: auto mode couldn't evaluate it\nTry again")])
    }

    @Test func withoutAMessageTheReasonIsShown() {
        let line = #"{"type":"system","subtype":"permission_denied","decision_reason_type":"classifier","#
            + #""decision_reason":"Too risky","tool_use_id":"toolu_4"}"#
        #expect(notices(decode(line)).map(\.text) == ["Not run: auto mode blocked it\nToo risky"])
    }

    @Test(arguments: [
        #"{"type":"system","subtype":"permission_denied"}"#,
        #"{"type":"system","subtype":"permission_denied","message":"  ","decision_reason":"","tool_use_id":"","tool_name":""}"#,
        #"{"type":"system","subtype":"permission_denied","message":7,"decision_reason_type":[1],"tool_use_id":{"a":1},"tool_name":3}"#,
    ])
    func malformedOrEmptyLineIsAPlainNoticeNeverRawJSON(_ line: String) {
        let outputs = decode(line)
        #expect(!outputs.contains(where: isUnrecognized))
        #expect(notices(outputs) == [AgentNotice(level: .warning, text: "Not run: permission denied")])
    }

    @Test func longMessageIsCapped() {
        let long = String(repeating: "m", count: ClaudeAdapter.maxPayloadStringLength * 2)
        let line = #"{"type":"system","subtype":"permission_denied","message":"\#(long)","tool_use_id":"toolu_5"}"#
        let text = notices(decode(line)).first?.text ?? ""
        #expect(text.count < ClaudeAdapter.maxPayloadStringLength + 200)
        #expect(text.hasPrefix("Not run: permission denied\nmmm"))
    }

    /// A scheduled command's lifecycle (a `/loop` wakeup firing, as seen live): bookkeeping, never `.unrecognized`.
    @Test func commandLifecycleLinesShowNothing() {
        let line = #"{"command_uuid":"dd9f9f10-9bdb-47fc-b9e0-69dd0ea04636","scheduled_for":1795099980000,"session_id":"s1","#
            + #""state":"started","type":"command_lifecycle","uuid":"240ae8a4","wakeup_source":"loop_wakeup"}"#
        #expect(decode(line) == [.deliveryRead(promptID: "dd9f9f10-9bdb-47fc-b9e0-69dd0ea04636")])
        #expect(decode(line, mode: .transcript).isEmpty)
    }

    @Test func transcriptModeIgnoresIt() {
        #expect(decode(Self.noVerdict, mode: .transcript).isEmpty)
    }
}
