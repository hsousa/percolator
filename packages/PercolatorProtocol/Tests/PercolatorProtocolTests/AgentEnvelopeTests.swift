import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct AgentEnvelopeTests {
    static let agent = AgentID(host: HostID(rawValue: "studio"), local: "a1")

    func roundTrip(_ envelope: Envelope) throws -> Envelope {
        try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope))
    }

    @Test func agentRequestsRoundTrip() throws {
        let requests: [Request] = [
            .agentPrompt(AgentPromptParams(agentID: Self.agent, text: "hi")),
            .agentInterrupt(AgentTarget(agentID: Self.agent)),
            .agentRespond(AgentRespondParams(agentID: Self.agent, requestID: "r1", decision: .allow)),
            .agentRespond(AgentRespondParams(agentID: Self.agent, requestID: "r1", decision: .deny(message: "no"))),
            .agentRespond(AgentRespondParams(agentID: Self.agent, requestID: "r1", decision: .answers([QuestionAnswer(question: "Tea?", answer: "Tea", notes: "hot")]))),
            .agentSubscribe(AgentTarget(agentID: Self.agent)),
            .agentUnsubscribe(AgentTarget(agentID: Self.agent)),
        ]
        for (id, request) in requests.enumerated() {
            let envelope = Envelope.request(id: UInt64(id), request)
            #expect(try roundTrip(envelope) == envelope)
        }
    }

    @Test func promptRequestGolden() throws {
        let envelope = Envelope.request(id: 4, .agentPrompt(AgentPromptParams(agentID: Self.agent, text: "hi")))
        let json = String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
        #expect(json == #"{"id":4,"method":"agent.prompt","params":{"agentID":"studio:a1","text":"hi"},"type":"req"}"#)
    }

    @Test func acceptedAndConversationResponsesRoundTrip() throws {
        var conversation = Conversation()
        conversation.apply(.userMessage(UserMessage(id: "u1", text: "hi", parentToolUseID: nil)))
        let accepted = Envelope.response(id: 1, .accepted)
        #expect(String(decoding: try PercolatorJSON.encoder().encode(accepted), as: UTF8.self) == #"{"id":1,"ok":true,"result":{"kind":"accepted"},"type":"res"}"#)
        #expect(try roundTrip(accepted) == accepted)
        let snapshot = Envelope.response(id: 2, .conversation(ConversationSnapshot(agentID: Self.agent, conversation: conversation, seq: 7)))
        #expect(try roundTrip(snapshot) == snapshot)
    }

    @Test func streamEnvelopeGolden() throws {
        let event = AgentStreamEvent(agentID: Self.agent, seq: 3, event: .toolResult(ToolResult(toolUseID: "t1", content: "ok", isError: false, truncated: false)))
        let envelope = Envelope.stream(event)
        let json = String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
        #expect(json == #"{"agent":"studio:a1","payload":{"type":"toolResult","value":{"content":"ok","isError":false,"toolUseID":"t1","truncated":false}},"seq":3,"type":"stream"}"#)
        #expect(try roundTrip(envelope) == envelope)
    }

    @Test func agentWithoutLastExitStillDecodes() throws {
        let json = #"{"id":"studio:a1","conversationID":null,"previousConversationIDs":[]}"#
        let agent = try PercolatorJSON.decoder().decode(Agent.self, from: Data(json.utf8))
        #expect(agent.lastExit == nil)
    }

    @Test func unknownExitReasonAndErrorCodeAreTolerated() throws {
        let exit = try PercolatorJSON.decoder().decode(AgentExit.self, from: Data(#"{"reason":"solarFlare","at":"2026-10-16T00:00:00Z"}"#.utf8))
        #expect(exit.reason == .crashed)
        let error = try PercolatorJSON.decoder().decode(ProtocolError.self, from: Data(#"{"code":"launchFailed","message":"no claude"}"#.utf8))
        #expect(error.code == .launchFailed)
    }
}
