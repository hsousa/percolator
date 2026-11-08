import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct JSONValueTests {
    @Test func decodesEveryKindAndRoundTrips() throws {
        let json = #"{"a":null,"b":true,"c":3,"d":"x","e":[1,"y"],"f":{"g":false}}"#
        let value = try PercolatorJSON.decoder().decode(JSONValue.self, from: Data(json.utf8))
        #expect(value["a"] == .null)
        #expect(value["b"] == .bool(true))
        #expect(value["c"]?.intValue == 3)
        #expect(value["d"]?.stringValue == "x")
        #expect(value["e"] == .array([.number(1), .string("y")]))
        #expect(value["f"]?["g"]?.boolValue == false)
        let encoded = try PercolatorJSON.encoder().encode(value)
        #expect(String(decoding: encoded, as: UTF8.self) == json)
    }
}

@Suite(.timeLimit(.minutes(1))) struct AgentEventTests {
    static let samples: [AgentEvent] = [
        .sessionStarted(AgentSessionInfo(conversationID: "s1", model: "opus", cwd: "/w", permissionMode: "default", slashCommands: ["compact"], agentVersion: "2.1.296")),
        .sessionStarted(AgentSessionInfo(conversationID: "s1", model: "haiku", cwd: nil, permissionMode: "auto", slashCommands: [], agentVersion: nil, effort: "medium")),
        .userMessage(UserMessage(id: "u1", text: "hi", parentToolUseID: nil)),
        .userMessage(UserMessage(id: "u", text: "hi", parentToolUseID: nil, sentAt: Date(timeIntervalSince1970: 1_800_000_000))),
        .assistantBlocks(AssistantBlocks(messageID: "m", parentToolUseID: nil, startIndex: 0, blocks: [.text("a")], sentAt: Date(timeIntervalSince1970: 1_800_000_000))),
        .messageStarted(MessageStart(messageID: "m1", parentToolUseID: "t0")),
        .blockStarted(BlockStart(messageID: "m1", index: 0, block: .toolUse(ToolUse(id: "t1", name: "Bash", input: .object(["command": .string("ls")]))))),
        .blockDelta(BlockDelta(messageID: "m1", index: 1, kind: .thinking, text: "hmm")),
        .assistantBlocks(AssistantBlocks(messageID: "m1", parentToolUseID: nil, startIndex: 2, blocks: [.text("done"), .other("redacted_thinking")])),
        .toolResult(ToolResult(toolUseID: "t1", content: "ok", isError: false, truncated: false)),
        .permissionRequested(PermissionRequest(
            id: "r1", toolName: "AskUserQuestion", toolUseID: "t2", input: .object([:]), description: nil,
            questions: [UserQuestion(question: "Tea?", header: "Drink", options: [QuestionOption(label: "Tea", description: nil)], multiSelect: false)]
        )),
        .permissionResolved(PermissionResolution(requestID: "r1", outcome: .answered)),
        .turnCompleted(TurnResult(isError: false, subtype: "success", text: "done", durationMs: 900, costUSD: 0.01)),
        .processExited(ProcessExit(status: 9, signaled: true, message: "boom")),
        .unrecognized(.object(["type": .string("mystery")])),
        .notice(AgentNotice(id: "n1", level: .warning, text: "Heads up", sentAt: Date(timeIntervalSince1970: 1_800_000_000))),
        .notice(AgentNotice(level: .info, text: "FYI")),
    ]

    @Test(arguments: samples)
    func roundTrips(_ event: AgentEvent) throws {
        let data = try PercolatorJSON.encoder().encode(event)
        #expect(try PercolatorJSON.decoder().decode(AgentEvent.self, from: data) == event)
    }

    @Test func wireFormatIsTypeAndValue() throws {
        let event = AgentEvent.blockDelta(BlockDelta(messageID: "m1", index: 0, kind: .text, text: "Hi"))
        let json = String(decoding: try PercolatorJSON.encoder().encode(event), as: UTF8.self)
        #expect(json == #"{"type":"blockDelta","value":{"index":0,"kind":"text","messageID":"m1","text":"Hi"}}"#)
    }

    @Test func unknownTypeDecodesAsUnrecognized() throws {
        let json = #"{"type":"hologram","value":{"x":1}}"#
        let event = try PercolatorJSON.decoder().decode(AgentEvent.self, from: Data(json.utf8))
        #expect(event == .unrecognized(.object(["type": .string("hologram"), "value": .object(["x": .number(1)])])))
    }

    @Test func malformedKnownPayloadDecodesAsUnrecognized() throws {
        let json = #"{"type":"userMessage","value":{"id":7}}"#
        let event = try PercolatorJSON.decoder().decode(AgentEvent.self, from: Data(json.utf8))
        guard case .unrecognized = event else { Issue.record("expected unrecognized, got \(event)"); return }
    }

    @Test func unknownBlockTypeAndOutcomeAreTolerated() throws {
        let block = try PercolatorJSON.decoder().decode(ContentBlock.self, from: Data(#"{"type":"image","value":{}}"#.utf8))
        #expect(block == .other("image"))
        let resolution = try PercolatorJSON.decoder().decode(PermissionResolution.self, from: Data(#"{"requestID":"r","outcome":"deferred"}"#.utf8))
        #expect(resolution.outcome == .cancelled)
    }
}

@Suite(.timeLimit(.minutes(1))) struct TolerantDecodingTests {
    static func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    static func encode<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    @Test func unknownBlockDeltaKindDecodesStandalone() throws {
        let delta = try Self.decode(BlockDelta.self, #"{"messageID":"m","index":0,"kind":"signature","text":"x"}"#)
        #expect(delta.kind == .unknown)
        var conversation = Conversation()
        conversation.apply(.blockDelta(delta))
        #expect(conversation.items == [.assistant(AssistantMessage(id: "m", parentToolUseID: nil, blocks: []))])
    }

    @Test func conversationDecodesWithoutLaterAddedFields() throws {
        let conversation = try Self.decode(Conversation.self, #"{"items":[]}"#)
        #expect(conversation == Conversation())
        #expect(try Self.decode(Conversation.self, "{}") == Conversation())
    }

    @Test func userMessageDecodesWithoutSentAt() throws {
        let event = try Self.decode(AgentEvent.self, #"{"type":"userMessage","value":{"id":"u","text":"hi"}}"#)
        guard case let .userMessage(message) = event else { Issue.record("expected userMessage, got \(event)"); return }
        #expect(message.sentAt == nil)
    }

    @Test func assistantBlocksDecodeWithoutSentAt() throws {
        let blocks = try Self.decode(AssistantBlocks.self, #"{"messageID":"m","startIndex":0,"blocks":[]}"#)
        #expect(blocks.sentAt == nil)
    }

    @Test func nilSentAtIsNotEncoded() throws {
        #expect(try !Self.encode(UserMessage(id: "u", text: "hi", parentToolUseID: nil)).contains("sentAt"))
        #expect(try !Self.encode(AssistantMessage(id: "m", parentToolUseID: nil, blocks: [])).contains("sentAt"))
        #expect(try !Self.encode(AssistantBlocks(messageID: "m", parentToolUseID: nil, startIndex: 0, blocks: [])).contains("sentAt"))
    }

    @Test func sentAtIsEncodedAsISO8601() throws {
        let message = UserMessage(id: "u", text: "hi", parentToolUseID: nil, sentAt: Date(timeIntervalSince1970: 0))
        #expect(try Self.encode(message).contains(#""sentAt":"1970-01-01T00:00:00.000Z""#))
    }

    @Test func permissionDecisionHasAPinnedShape() throws {
        #expect(try Self.encode(PermissionDecision.allow) == #"{"allow":{}}"#)
        #expect(try Self.encode(PermissionDecision.deny(message: "no")) == #"{"deny":{"message":"no"}}"#)
        #expect(try Self.encode(PermissionDecision.deny(message: nil)) == #"{"deny":{}}"#)
        #expect(try Self.encode(PermissionDecision.answer(["q": "a"])) == #"{"answer":{"_0":{"q":"a"}}}"#)
        for decision in [PermissionDecision.allow, .deny(message: "no"), .deny(message: nil), .answer(["q": "a"])] {
            #expect(try Self.decode(PermissionDecision.self, Self.encode(decision)) == decision)
        }
    }

    @Test func agentExitHasAPinnedShape() throws {
        let exit = AgentExit(reason: .daemonRestart, message: "m", at: Date(timeIntervalSince1970: 0))
        #expect(try Self.encode(exit) == #"{"at":"1970-01-01T00:00:00.000Z","message":"m","reason":"daemonRestart"}"#)
        #expect(try Self.decode(AgentExit.self, Self.encode(exit)) == exit)
        #expect(try Self.decode(AgentExit.self, #"{"at":"1970-01-01T00:00:00Z","reason":"gremlins"}"#).reason == .crashed)
    }
}
