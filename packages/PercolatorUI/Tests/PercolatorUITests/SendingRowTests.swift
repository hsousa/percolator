import PercolatorClient
import PercolatorProtocol
import Testing

@testable import PercolatorUI

/// The prompt being sent (`AgentSession.sending`) as a transcript row.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SendingRowTests {
    static let prompt = UserMessage(id: "sending-1", text: "go", parentToolUseID: nil)

    @Test func theIncrementalTranscriptAddsAndDropsItWithNoConversationChange() {
        let transcript = IncrementalTranscript(showingActivity: true)
        let conversation = Conversation()
        func rows(_ sending: UserMessage?, changes: ConversationChanges?) -> [TranscriptRow] {
            Array(transcript.rows(
                from: conversation, revision: 1, changes: changes, activity: AgentActivity(), now: .now, sending: sending))
        }
        #expect(rows(nil, changes: nil).isEmpty)
        #expect(rows(Self.prompt, changes: ConversationChanges()) == [.sending(Self.prompt)])
        #expect(rows(nil, changes: ConversationChanges()).isEmpty)
    }
}
