import Foundation
import PercolatorProtocol
@testable import PercolatorCore
import Testing

/// `ClaudeConnection` is a thin seam over `ClaudeAdapter`: every message it builds and every line it decodes must equal
/// what the adapter's statics give today, byte for byte.
@Suite(.timeLimit(.minutes(1))) struct ClaudeConnectionTests {
    // MARK: Capabilities

    @Test func claudeHasEveryCapability() {
        #expect(ClaudeConnection().capabilities == ProviderCapabilities(liveSettings: true, backgroundTasks: true, askQuestion: true))
        #expect(ClaudeConnection().displayName == "Claude")
    }

    // MARK: Encoders

    @Test func promptEqualsUserMessage() {
        let connection = ClaudeConnection()
        for text in ["hello", "", "multi\nline \"quoted\" / slash", "émoji 🎉"] {
            let turn = TurnRequest(text: text, settings: AgentSettings(model: "opus"), requestID: "percolator-ctl-9")
            #expect(connection.prompt(turn) == ClaudeAdapter.userMessage(turn))
        }
    }

    @Test func respondEqualsPermissionResponse() {
        let connection = ClaudeConnection()
        let input: JSONValue = .object(["command": .string("ls"), "nested": .object(["a": .number(1)])])
        let decisions: [PermissionDecision] = [.allow, .deny(message: nil), .deny(message: "no"), .answers([QuestionAnswer(question: "Which?", answer: "A", notes: "n")])]
        for decision in decisions {
            #expect(
                connection.respond(requestID: "req-1", decision: decision, input: input)
                    == ClaudeAdapter.permissionResponse(requestID: "req-1", decision: decision, input: input)
            )
        }
    }

    @Test func rejectUnsupportedEqualsControlError() {
        let connection = ClaudeConnection()
        #expect(
            connection.rejectUnsupported(requestID: "r9", message: "Percolator doesn't handle hook_callback requests")
                == ClaudeAdapter.controlError(requestID: "r9", message: "Percolator doesn't handle hook_callback requests")
        )
    }

    @Test func interruptUsesAFreshPercolatorID() throws {
        let connection = ClaudeConnection()
        let first = connection.interrupt()
        let second = connection.interrupt()
        let firstID = try Self.requestID(first)
        let secondID = try Self.requestID(second)
        #expect(firstID != secondID)
        for (data, id) in [(first, firstID), (second, secondID)] {
            #expect(Self.isPercolatorID(id))
            #expect(data == ClaudeAdapter.interrupt(requestID: id))
        }
    }

    @Test func stopTaskUsesAFreshPercolatorID() throws {
        let connection = ClaudeConnection()
        let first = connection.stopTask(id: "task-7")
        let second = connection.stopTask(id: "task-7")
        let firstID = try Self.requestID(first)
        let secondID = try Self.requestID(second)
        #expect(firstID != secondID)
        for (data, id) in [(first, firstID), (second, secondID)] {
            #expect(Self.isPercolatorID(id))
            #expect(data == ClaudeAdapter.stopTask(requestID: id, taskID: "task-7"))
        }
    }

    // MARK: Settings

    @Test func everySettingChangeIsEncodedLikeTheAdapter() {
        let connection = ClaudeConnection()
        #expect(connection.setting(.model("claude-opus-4-1"), requestID: "percolator-ctl-1") == ClaudeAdapter.setModel("claude-opus-4-1", requestID: "percolator-ctl-1"))
        #expect(connection.setting(.effort("high"), requestID: "percolator-ctl-2") == ClaudeAdapter.setEffort("high", requestID: "percolator-ctl-2"))
        #expect(connection.setting(.permissionMode("plan"), requestID: "percolator-ctl-3") == ClaudeAdapter.setPermissionMode("plan", requestID: "percolator-ctl-3"))
        #expect(connection.setting(.getSettings, requestID: "percolator-ctl-4") == ClaudeAdapter.getSettings(requestID: "percolator-ctl-4"))
    }

    @Test func settingKindsNameTheRequestTheyAnswer() {
        #expect(ProviderSettingChange.model("m").kind == .setModel)
        #expect(ProviderSettingChange.effort("e").kind == .setEffort)
        #expect(ProviderSettingChange.permissionMode("p").kind == .setPermissionMode)
        #expect(ProviderSettingChange.getSettings.kind == .getSettings)
    }

    // MARK: Handshake

    @Test func handshakeIsInitializeThenGetSettingsWithTheCallersIDsAwaitingNeither() async {
        let connection = ClaudeConnection()
        var next = 0
        let context = HandshakeContext(.resume(UUID().uuidString.lowercased()), settings: AgentSettings(model: "opus"), workspace: URL(fileURLWithPath: "/w"))
        let steps = await connection.handshake(context) {
            next += 1
            return "percolator-ctl-\(next)"
        }
        #expect(steps == [
            .request(
                HandshakeRequest(kind: .initialize, requestID: "percolator-ctl-1", message: ClaudeAdapter.initialize(requestID: "percolator-ctl-1")),
                awaited: false, timeout: nil),
            .request(
                HandshakeRequest(kind: .getSettings, requestID: "percolator-ctl-2", message: ClaudeAdapter.getSettings(requestID: "percolator-ctl-2")),
                awaited: false, timeout: nil),
        ])
        #expect(next == 2)
    }

    @Test func theCodexOnlyRequestKindsParseAsAcknowledged() {
        for kind in [ProviderRequestKind.threadStart, .threadResume, .modelList] {
            #expect(ClaudeConnection().parse(.object(["thread": .object(["id": .string("t")])]), for: kind) == .acknowledged)
        }
    }

    // MARK: Parsing answers

    @Test func parsesAnInitializeAnswer() {
        let payload: JSONValue = .object([
            "models": .array([
                .object(["value": .string("default"), "displayName": .string("Default"), "supportedEffortLevels": .array([.string("low"), .string("high")])]),
                .object(["displayName": .string("No value, skipped")]),
                .object(["value": .string("sonnet")]),
            ]),
            "commands": .array([
                .object(["name": .string("review"), "description": .string("Review it")]), .object(["name": .number(3)]),
                .object(["name": .string("ptr:issue"), "argumentHint": .string("<n>")]),
            ]),
            "account": .object(["subscriptionType": .string("Claude Max")]),
            "current_permission_mode": .string("acceptEdits"),
        ])
        let parsed = ClaudeConnection().parse(payload, for: .initialize)
        #expect(parsed == .initialized(
            catalog: ClaudeAdapter.catalog(fromInitialize: payload),
            commands: ClaudeAdapter.commands(fromInitialize: payload),
            commandDetails: ClaudeAdapter.commandDetails(fromInitialize: payload),
            plan: ClaudeAdapter.plan(fromInitialize: payload),
            permissionMode: ClaudeAdapter.mode(fromInitialize: payload)
        ))
        guard case let .initialized(catalog, commands, details, plan, mode) = parsed else { return }
        #expect(catalog.map(\.value) == ["default", "sonnet"])
        #expect(commands == ["review", "ptr:issue"])
        #expect(details == [.init(name: "review", description: "Review it"), .init(name: "ptr:issue", argumentHint: "<n>")])
        #expect(plan == "Claude Max")
        #expect(mode == "acceptEdits")
    }

    @Test func aGarbledInitializeAnswerReportsNothingButStillClearsThePlan() {
        for payload: JSONValue in [.null, .string("garbage"), .array([]), .object(["models": .string("no"), "commands": .number(1), "account": .string("x")])] {
            #expect(ClaudeConnection().parse(payload, for: .initialize) == .initialized(catalog: [], commands: [], commandDetails: [], plan: nil, permissionMode: nil))
        }
    }

    @Test func parsesAGetSettingsAnswer() {
        let payload: JSONValue = .object(["applied": .object(["model": .string("claude-sonnet-4-5"), "effort": .string("medium")])])
        #expect(ClaudeConnection().parse(payload, for: .getSettings) == .settings(model: "claude-sonnet-4-5", effort: "medium"))
        #expect(ClaudeConnection().parse(.object(["applied": .object(["model": .number(1)])]), for: .getSettings) == .settings(model: nil, effort: nil))
        #expect(ClaudeConnection().parse(.string("garbage"), for: .getSettings) == .settings(model: nil, effort: nil))
    }

    @Test func parsesASetPermissionModeAnswer() {
        #expect(ClaudeConnection().parse(.object(["mode": .string("plan")]), for: .setPermissionMode) == .permissionMode("plan"))
        #expect(ClaudeConnection().parse(.object([:]), for: .setPermissionMode) == .permissionMode(nil))
        #expect(ClaudeConnection().parse(.null, for: .setPermissionMode) == .permissionMode(nil))
    }

    @Test func setModelAndSetEffortAnswersAreAcknowledgements() {
        let payload: JSONValue = .object(["mode": .string("plan"), "applied": .object(["model": .string("x")])])
        #expect(ClaudeConnection().parse(payload, for: .setModel) == .acknowledged)
        #expect(ClaudeConnection().parse(payload, for: .setEffort) == .acknowledged)
    }

    // MARK: Decoding

    @Test(arguments: ["ask-question", "background-tasks-stop", "background-tasks", "interrupt-then-deny", "text-turn", "thinking-and-tool", "tool-approval"])
    func decodesFixturesLikeTheAdapter(_ name: String) throws {
        var connection = ClaudeConnection()
        let decoded = try ClaudeFixtures.lines(name).flatMap { connection.decode(line: $0) }
        #expect(decoded == (try ClaudeFixtures.decode(name)))
        #expect(!decoded.isEmpty)
    }

    @Test func malformedAndUnknownLinesDecodeLikeTheAdapter() {
        let lines: [Data] = [
            Data(),
            Data("not json".utf8),
            Data("{\"no\":\"type\"}".utf8),
            Data("{\"type\":7}".utf8),
            Data("{\"type\":\"mystery\"}".utf8),
            Data("{\"type\":\"system\",\"subtype\":\"mystery\"}".utf8),
            Data("{\"type\":\"keep_alive\"}".utf8),
            Data([0xFF, 0xFE, 0x00]),
            Data(String(repeating: "x", count: 10_000).utf8),
        ]
        var connection = ClaudeConnection()
        var adapter = ClaudeAdapter()
        for line in lines {
            #expect(connection.decode(line: line) == adapter.decode(line))
        }
        var fresh = ClaudeConnection()
        #expect(fresh.decode(line: Data("not json".utf8)) == [.event(.unrecognized(.string("not json")))])
        let oversized = fresh.decode(line: Data(String(repeating: "x", count: 10_000).utf8))
        #expect(oversized == [.event(.unrecognized(.string(String(repeating: "x", count: 4096))))])
    }

    // MARK: Judgements

    @Test func conversationIDsAreClaudeSessionIDs() {
        let connection = ClaudeConnection()
        let ids = [
            "00000000-0000-4000-8000-000000000001", "6F9619FF-8B86-D011-B42D-00C04FC964FF", "", "not-a-uuid",
            "00000000-0000-4000-8000-00000000000", "00000000-0000-4000-8000-0000000000012", "../../etc/passwd",
            "{00000000-0000-4000-8000-000000000001}",
        ]
        for id in ids {
            #expect(connection.isValidConversationID(id) == ClaudeLaunch.isValidSessionID(id))
        }
        #expect(connection.isValidConversationID("00000000-0000-4000-8000-000000000001"))
        #expect(!connection.isValidConversationID("not-a-uuid"))
    }

    @Test func authFailuresAreAuthFailureDetectors() {
        let connection = ClaudeConnection()
        let texts = [
            "OAuth token has expired. Please run /login", "Failed to authenticate. API Error: 401", "Failed to authenticate MCP server",
            "authentication_error", "", "   ", "Everything is fine", String(repeating: "oauth token expired ", count: 200),
        ]
        for text in texts {
            #expect(connection.isAuthFailure(resultText: text) == AuthFailureDetector.isAuthFailure(text))
            let stderr = "noise\n" + text + "\n"
            #expect(connection.isAuthFailure(stderr: stderr) == AuthFailureDetector.isAuthFailure(stderr: stderr))
        }
        #expect(connection.isAuthFailure(resultText: "OAuth token has expired. Please run /login"))
        #expect(!connection.isAuthFailure(resultText: "Everything is fine"))
        #expect(connection.isAuthFailure(stderr: String(repeating: "x", count: 5000) + "\nPlease run /login\n"))
    }

    // MARK: Helpers

    private static func requestID(_ data: Data) throws -> String {
        let json = try JSONDecoder().decode(JSONValue.self, from: data)
        return try #require(json["request_id"]?.stringValue)
    }

    /// `percolator-` then a lowercase UUID, as the runner minted them before the seam.
    private static func isPercolatorID(_ id: String) -> Bool {
        guard id.hasPrefix("percolator-") else { return false }
        let uuid = String(id.dropFirst("percolator-".count))
        return UUID(uuidString: uuid) != nil && uuid == uuid.lowercased()
    }
}
