import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// What `ClaudeAdapter` reads for the status line (context, usage windows, control responses) and the control requests it builds.
@Suite(.timeLimit(.minutes(1))) struct ClaudeAdapterStatusTests {
    private func fixtureLine(_ name: String, _ number: Int) throws -> Data {
        try ClaudeFixtures.lines(name)[number - 1]
    }

    private func decode(_ line: String, mode: ClaudeAdapter.Mode = .stream) -> [ProviderOutput] {
        var adapter = ClaudeAdapter(mode: mode)
        return adapter.decode(Data(line.utf8))
    }

    private func json(_ data: Data) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: data)
    }

    // MARK: Context usage

    @Test func anAssistantLineCarriesItsContextUsageAfterItsContent() throws {
        var adapter = ClaudeAdapter()
        let outputs = adapter.decode(try fixtureLine("text-turn", 6))
        try #require(outputs.count == 3)
        guard case .event(.assistantBlocks) = outputs[0] else { Issue.record("no blocks: \(outputs)"); return }
        #expect(outputs[1] == .contextUsage(usedTokens: 2 + 16797 + 13403 + 9))
        #expect(outputs[2] == .cacheTTL(seconds: 3600), "the reply wrote the 1 h cache (#449)")
    }

    @Test func aSubagentsAssistantLineHasNoContextUsage() {
        let outputs = decode(FakeLine.assistantUsage(input: 1, cacheRead: 2, cacheCreation: 3, output: 4, parent: "toolu_p"))
        #expect(outputs.count == 1)
        #expect(!outputs.contains { if case .contextUsage = $0 { true } else { false } })
    }

    @Test func anAssistantLineWithoutUsageHasNoContextUsage() {
        let outputs = decode(FakeLine.text("hi"))
        #expect(outputs.count == 1)
    }

    @Test func partialUsageCountsWhatIsThere() {
        let line = #"{"type":"assistant","message":{"id":"m","content":[],"usage":{"input_tokens":5,"output_tokens":7}},"parent_tool_use_id":null}"#
        #expect(decode(line).last == .contextUsage(usedTokens: 12))
        let empty = #"{"type":"assistant","message":{"id":"m","content":[],"usage":{}},"parent_tool_use_id":null}"#
        #expect(decode(empty).count == 1)
    }

    // MARK: Context window

    @Test func aResultCarriesTheContextWindowBeforeTheTurnEnd() throws {
        var adapter = ClaudeAdapter()
        let outputs = adapter.decode(try fixtureLine("text-turn", 11))
        try #require(outputs.count == 2)
        #expect(outputs[0] == .contextWindow(1_000_000, model: nil))
        guard case .event(.turnCompleted) = outputs[1] else { Issue.record("no turn end: \(outputs)"); return }
    }

    @Test func aResultWithoutModelUsageHasNoContextWindow() {
        #expect(decode(FakeLine.result("ok")).count == 1)
        let emptyUsage = #"{"type":"result","subtype":"success","is_error":false,"modelUsage":{}}"#
        #expect(decode(emptyUsage).count == 1)
        let noWindow = #"{"type":"result","subtype":"success","is_error":false,"modelUsage":{"m":{"inputTokens":1}}}"#
        #expect(decode(noWindow).count == 1)
    }

    private let twoModels = #"{"type":"result","subtype":"success","is_error":false,"modelUsage":{"claude-haiku":{"contextWindow":200000},"claude-opus":{"contextWindow":1000000}}}"#

    @Test func twoModelUsageEntriesPickTheAssistantsModel() {
        var adapter = ClaudeAdapter()
        _ = adapter.decode(Data(FakeLine.assistantUsage(input: 1, cacheRead: 0, cacheCreation: 0, output: 1, model: "claude-haiku").utf8))
        // A subagent on another model doesn't change which entry is the main thread's.
        _ = adapter.decode(Data(FakeLine.assistantUsage(input: 1, cacheRead: 0, cacheCreation: 0, output: 1, parent: "toolu_p", model: "claude-opus").utf8))
        // The window comes with the model key it was read under.
        #expect(adapter.decode(Data(twoModels.utf8)).first == .contextWindow(200_000, model: "claude-haiku"))
    }

    @Test func twoModelUsageEntriesWithoutAMatchPickTheLargestWindow() {
        var adapter = ClaudeAdapter()
        #expect(adapter.decode(Data(twoModels.utf8)).first == .contextWindow(1_000_000, model: nil))
        _ = adapter.decode(Data(FakeLine.assistantUsage(input: 1, cacheRead: 0, cacheCreation: 0, output: 1, model: "claude-other").utf8))
        #expect(adapter.decode(Data(twoModels.utf8)).first == .contextWindow(1_000_000, model: nil))
    }

    // MARK: Usage windows

    @Test func anAllowedRateLimitEventCarriesTheUsageWindowsAndNoLimit() throws {
        var adapter = ClaudeAdapter()
        let outputs = adapter.decode(try fixtureLine("text-turn", 10))
        #expect(outputs == [.usageWindows(
            fiveHour: UsageWindow(utilization: 0.21, resetsAt: Date(timeIntervalSince1970: 1_792_191_600), durationMinutes: 300),
            sevenDay: UsageWindow(utilization: 0.71, resetsAt: Date(timeIntervalSince1970: 1_792_465_200), durationMinutes: 10_080)
        )])
    }

    @Test func aRejectedRateLimitEventCarriesBothTheWindowsAndTheLimit() {
        let line = FakeLine.rateLimit(status: "rejected", type: "five_hour", resetsAt: 1_792_191_600, fiveHour: (1.0, 1_792_191_600), sevenDay: nil)
        let outputs = decode(line)
        #expect(outputs == [
            .usageWindows(fiveHour: UsageWindow(utilization: 1.0, resetsAt: Date(timeIntervalSince1970: 1_792_191_600), durationMinutes: 300), sevenDay: nil),
            .event(.limitReached(AgentLimit(kind: .session, resetsAt: Date(timeIntervalSince1970: 1_792_191_600), overageAvailable: false))),
        ])
    }

    @Test func aRateLimitEventWithoutWindowsEmitsNoUsage() {
        let none = FakeLine.rateLimit(status: "allowed", type: "five_hour", resetsAt: 1, fiveHour: nil, sevenDay: nil)
        #expect(decode(none).isEmpty)
        let empty = #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","unifiedWindows":{}}}"#
        #expect(decode(empty).isEmpty)
        let junk = #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","unifiedWindows":{"five_hour":{"resetsAt":5},"seven_day":"x"}}}"#
        #expect(decode(junk).isEmpty)
    }

    @Test func oneWindowAloneIsEnough() {
        let line = FakeLine.rateLimit(status: "allowed", type: "seven_day", resetsAt: 9, fiveHour: nil, sevenDay: (0.5, 1_792_465_200))
        #expect(decode(line) == [.usageWindows(fiveHour: nil, sevenDay: UsageWindow(utilization: 0.5, resetsAt: Date(timeIntervalSince1970: 1_792_465_200), durationMinutes: 10_080))])
    }

    @Test func utilizationIsClampedAndAMissingResetStaysNil() {
        let line = #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","unifiedWindows":{"five_hour":{"utilization":1.7},"seven_day":{"utilization":-0.2,"resetsAt":0}}}}"#
        #expect(decode(line) == [.usageWindows(
            fiveHour: UsageWindow(utilization: 1, resetsAt: nil, durationMinutes: 300),
            sevenDay: UsageWindow(utilization: 0, resetsAt: Date(timeIntervalSince1970: 0), durationMinutes: 10_080)
        )])
    }

    // MARK: Control responses

    @Test func aSuccessfulControlResponseCarriesItsPayload() {
        let line = #"{"type":"control_response","response":{"subtype":"success","request_id":"r3","response":{"mode":"plan"}}}"#
        #expect(decode(line) == [.controlResponse(requestID: "r3", result: .success(.object(["mode": .string("plan")])))])
    }

    @Test func aSuccessfulControlResponseWithoutPayloadIsNull() {
        let line = #"{"type":"control_response","response":{"subtype":"success","request_id":"r5"}}"#
        #expect(decode(line) == [.controlResponse(requestID: "r5", result: .success(.null))])
    }

    @Test func anErrorControlResponseCarriesItsMessage() {
        let line = #"{"type":"control_response","response":{"subtype":"error","request_id":"r4","error":"Unsupported control request subtype: set_effort"}}"#
        #expect(decode(line) == [.controlResponse(requestID: "r4", result: .failure(ProviderFailure(message: "Unsupported control request subtype: set_effort")))])
        let bare = #"{"type":"control_response","response":{"subtype":"error","request_id":"r4"}}"#
        #expect(decode(bare) == [.controlResponse(requestID: "r4", result: .failure(ProviderFailure(message: "")))])
    }

    @Test(arguments: [
        #"{"type":"control_response"}"#,
        #"{"type":"control_response","response":"x"}"#,
        #"{"type":"control_response","response":{"subtype":"success"}}"#,
        #"{"type":"control_response","response":{"subtype":"success","request_id":7}}"#,
        #"{"type":"control_response","response":{"subtype":"weird","request_id":"r1"}}"#,
    ])
    func aMalformedControlResponseIsIgnored(_ line: String) {
        #expect(decode(line).isEmpty)
    }

    // MARK: Builders

    @Test func controlRequestBuildersProduceTheirExactJSON() throws {
        func request(_ data: Data, _ body: [String: JSONValue]) throws {
            #expect(data.last == 0x0A)
            #expect(try json(data) == .object([
                "type": .string("control_request"), "request_id": .string("q1"), "request": .object(body),
            ]))
        }
        try request(ClaudeAdapter.initialize(requestID: "q1"), ["subtype": .string("initialize")])
        try request(ClaudeAdapter.getSettings(requestID: "q1"), ["subtype": .string("get_settings")])
        try request(ClaudeAdapter.setModel("opus[1m]", requestID: "q1"), ["subtype": .string("set_model"), "model": .string("opus[1m]")])
        try request(ClaudeAdapter.setPermissionMode("plan", requestID: "q1"), ["subtype": .string("set_permission_mode"), "mode": .string("plan")])
        try request(ClaudeAdapter.setEffort("high", requestID: "q1"), [
            "subtype": .string("apply_flag_settings"), "settings": .object(["effortLevel": .string("high")]),
        ])
    }

    @Test func aBuiltRequestIsASingleLine() {
        let data = ClaudeAdapter.setModel("a\nb", requestID: "q\"1")
        #expect(data.filter { $0 == 0x0A }.count == 1)
    }

    // MARK: Payload readers

    private let initializePayload: JSONValue = .object([
        "account": .object(["email": .string("x@y.z")]),
        "current_permission_mode": .string("default"),
        "models": .array([
            .object([
                "value": .string("default"), "resolvedModel": .string("claude-opus-5"), "displayName": .string("Default (recommended)"),
                "description": .string("Opus 5"), "supportedEffortLevels": .array([.string("low"), .string("high"), .number(3)]),
            ]),
            .object(["value": .string("haiku"), "displayName": .string("Haiku")]),
            .object(["displayName": .string("No value")]),
            .object(["value": .string("only-value")]),
        ]),
    ])

    @Test func theCatalogReadsAliasesAndModelsWithoutEffortLevels() {
        #expect(ClaudeAdapter.catalog(fromInitialize: initializePayload) == [
            ModelInfo(value: "default", resolvedModel: "claude-opus-5", displayName: "Default (recommended)", description: "Opus 5", effortLevels: ["low", "high"]),
            ModelInfo(value: "haiku", displayName: "Haiku"),
            // A model without a display name shows its value.
            ModelInfo(value: "only-value", displayName: "only-value"),
        ])
    }

    @Test func aCatalogWithoutModelsIsEmpty() {
        #expect(ClaudeAdapter.catalog(fromInitialize: .object([:])).isEmpty)
        #expect(ClaudeAdapter.catalog(fromInitialize: .null).isEmpty)
        #expect(ClaudeAdapter.catalog(fromInitialize: .object(["models": .string("x")])).isEmpty)
    }

    @Test func slashCommandNamesAreReadFromTheCommandsList() {
        let payload: JSONValue = .object(["commands": .array([
            .object(["name": .string("compact"), "description": .string("Compact"), "argumentHint": .string("")]),
            .object(["name": .string("ptr:issue"), "description": .string(""), "argumentHint": .string("<n>")]),
            .object(["description": .string("no name")]),
            .object(["name": .number(7)]),
            .string("bare"),
            .object(["name": .string("compact")]),
        ])])
        #expect(ClaudeAdapter.commands(fromInitialize: payload) == ["compact", "ptr:issue"])
    }

    @Test func slashCommandsAreEmptyWithoutAUsableList() {
        #expect(ClaudeAdapter.commands(fromInitialize: .object([:])).isEmpty)
        #expect(ClaudeAdapter.commands(fromInitialize: .null).isEmpty)
        #expect(ClaudeAdapter.commands(fromInitialize: .object(["commands": .string("x")])).isEmpty)
    }

    // MARK: Slash command details (#269)

    @Test func slashCommandDetailsKeepDescriptionsAndHints() {
        let payload: JSONValue = .object(["commands": .array([
            .object(["name": .string("compact"), "description": .string("Compact"), "argumentHint": .string("")]),
            .object(["name": .string("ptr:issue"), "description": .string(""), "argumentHint": .string("<n>")]),
            .object(["name": .string("x")]),
        ])])
        #expect(ClaudeAdapter.commandDetails(fromInitialize: payload) == [
            .init(name: "compact", description: "Compact"), .init(name: "ptr:issue", argumentHint: "<n>"), .init(name: "x"),
        ])
    }

    @Test func slashCommandDetailsAreEmptyWithoutAUsableList() {
        #expect(ClaudeAdapter.commandDetails(fromInitialize: .object([:])).isEmpty)
        #expect(ClaudeAdapter.commandDetails(fromInitialize: .null).isEmpty)
        #expect(ClaudeAdapter.commandDetails(fromInitialize: .object(["commands": .string("x")])).isEmpty)
        #expect(ClaudeAdapter.commandDetails(fromInitialize: .object(["commands": .object(["name": .string("x")])])).isEmpty)
    }

    @Test func slashCommandDetailsIgnoreNonStringTextAndSkipUnusableEntries() {
        let payload: JSONValue = .object(["commands": .array([
            // Older Claude: no description or hint keys at all.
            .object(["name": .string("old")]),
            .object(["name": .string("typed"), "description": .number(3), "argumentHint": .object(["x": .string("y")])]),
            .object(["name": .string("nulls"), "description": .null, "argumentHint": .array([.string("<n>")])]),
            .object(["description": .string("no name")]),
            .object(["name": .number(7), "description": .string("numeric name")]),
            .string("bare"),
            // Hostile names are dropped whole, text and all.
            .object(["name": .string("bad\u{202E}name"), "description": .string("spoof")]),
            .object(["name": .string("new\nline"), "description": .string("x")]),
            .object(["name": .string("/"), "description": .string("empty")]),
            .object(["name": .string(String(repeating: "n", count: 500)), "description": .string("long")]),
            // A leading slash goes; the first of a duplicate name wins.
            .object(["name": .string("/review"), "description": .string("  Review\nthe diff  "), "argumentHint": .string("\t<pr>\u{200B}")]),
            .object(["name": .string("review"), "description": .string("second")]),
        ])])
        #expect(ClaudeAdapter.commandDetails(fromInitialize: payload) == [
            .init(name: "old"), .init(name: "typed"), .init(name: "nulls"),
            .init(name: "review", description: "Review the diff", argumentHint: "<pr>"),
        ])
    }

    @Test func slashCommandDetailsCapTheirText() throws {
        let long = String(repeating: "d", count: 1_000)
        let payload: JSONValue = .object(["commands": .array([
            .object(["name": .string("a"), "description": .string(long), "argumentHint": .string(long)]),
        ])])
        let detail = try #require(ClaudeAdapter.commandDetails(fromInitialize: payload).first)
        #expect(detail.description?.utf8.count == SlashCommandDetail.maxDescriptionBytes)
        #expect(detail.argumentHint?.utf8.count == SlashCommandDetail.maxHintBytes)
    }

    @Test func appliedSettingsAndModesAreRead() {
        let settings: JSONValue = .object(["applied": .object(["model": .string("opus"), "effort": .string("xhigh")]), "effective": .object([:])])
        let applied = ClaudeAdapter.applied(fromGetSettings: settings)
        #expect(applied.model == "opus")
        #expect(applied.effort == "xhigh")
        #expect(ClaudeAdapter.mode(fromInitialize: initializePayload) == "default")
        #expect(ClaudeAdapter.mode(fromSetPermissionMode: .object(["mode": .string("plan")])) == "plan")
    }

    @Test func missingKeysReadAsNil() {
        for payload in [JSONValue.null, .object([:]), .object(["applied": .string("x")]), .object(["applied": .object([:])])] {
            let applied = ClaudeAdapter.applied(fromGetSettings: payload)
            #expect(applied.model == nil)
            #expect(applied.effort == nil)
        }
        #expect(ClaudeAdapter.mode(fromInitialize: .object([:])) == nil)
        #expect(ClaudeAdapter.mode(fromInitialize: .object(["current_permission_mode": .number(1)])) == nil)
        #expect(ClaudeAdapter.mode(fromSetPermissionMode: .null) == nil)
    }

    // MARK: Transcript mode

    @Test func transcriptContextUsageIsTheLastTopLevelAssistantUsage() throws {
        var adapter = ClaudeAdapter(mode: .transcript)
        #expect(adapter.transcriptContextUsage == nil)
        for line in try ClaudeFixtures.lines("transcript-interrupt-then-deny") { _ = adapter.decode(line) }
        #expect(adapter.transcriptContextUsage == 2 + 43374 + 955 + 16)
    }

    @Test func transcriptModeEmitsNoContextOutputsAndIgnoresSidechainUsage() {
        var adapter = ClaudeAdapter(mode: .transcript)
        let top = #"{"type":"assistant","message":{"id":"m1","model":"x","content":[],"usage":{"input_tokens":1,"output_tokens":2}}}"#
        let side = #"{"type":"assistant","isSidechain":true,"message":{"id":"m2","content":[],"usage":{"input_tokens":100,"output_tokens":200}}}"#
        let outputs = adapter.decode(Data(top.utf8)) + adapter.decode(Data(side.utf8))
        #expect(!outputs.contains { if case .contextUsage = $0 { true } else { false } })
        #expect(adapter.transcriptContextUsage == 3)
        var stream = ClaudeAdapter()
        _ = stream.decode(Data(top.utf8))
        #expect(stream.transcriptContextUsage == nil)
    }
}

/// `FakeClaude`'s control-reply directives.
@Suite(.timeLimit(.minutes(1))) struct FakeClaudeControlTests {
    /// Runs the fake with `steps`, writes `input` lines to its stdin, and returns its stdout lines.
    private func run(_ steps: [String], input: [String]) throws -> (stdout: [String], fake: FakeClaude) {
        let temp = FileManager.default.temporaryDirectory.appending(path: "fake-control-\(UUID().uuidString.prefix(6))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let fake = try FakeClaude.make(in: temp)
        try fake.enqueue(steps)
        let process = Process()
        process.executableURL = fake.executable
        process.environment = fake.environment
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try process.run()
        stdin.fileHandleForWriting.write(Data((input.joined(separator: "\n") + "\n").utf8))
        try stdin.fileHandleForWriting.close()
        let output = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (output.split(separator: "\n").map(String.init), fake)
    }

    @Test func controlAnswersARequestWithTheSameID() throws {
        let request = String(decoding: ClaudeAdapter.setPermissionMode("plan", requestID: "req-42").dropLast(), as: UTF8.self)
        let (stdout, fake) = try run([#"#control {"mode":"plan"}"#], input: [request])
        defer { try? FileManager.default.removeItem(at: fake.directory.deletingLastPathComponent()) }
        try #require(stdout.count == 1)
        var adapter = ClaudeAdapter()
        #expect(adapter.decode(Data(stdout[0].utf8)) == [.controlResponse(requestID: "req-42", result: .success(.object(["mode": .string("plan")])))])
        #expect(fake.stdinLines() == [request])
    }

    @Test func controlErrorAndSilentAndTheHelpers() throws {
        let first = String(decoding: ClaudeAdapter.getSettings(requestID: "a1").dropLast(), as: UTF8.self)
        let second = String(decoding: ClaudeAdapter.setEffort("high", requestID: "a2").dropLast(), as: UTF8.self)
        let third = String(decoding: ClaudeAdapter.initialize(requestID: "a3").dropLast(), as: UTF8.self)
        let models = [ModelInfo(value: "opus", resolvedModel: "claude-opus-5", displayName: "Opus", effortLevels: ["low"])]
        let (stdout, fake) = try run([
            "#control-error Unsupported control request subtype: set_effort",
            "#control-silent",
            "#control " + FakeLine.initializeResponse(models: models, mode: "plan"),
        ], input: [first, second, third])
        defer { try? FileManager.default.removeItem(at: fake.directory.deletingLastPathComponent()) }
        try #require(stdout.count == 2)
        var adapter = ClaudeAdapter()
        #expect(adapter.decode(Data(stdout[0].utf8)) == [.controlResponse(requestID: "a1", result: .failure(ProviderFailure(message: "Unsupported control request subtype: set_effort")))])
        guard case let .controlResponse(id, .success(payload)) = adapter.decode(Data(stdout[1].utf8)).first else { Issue.record("no payload: \(stdout)"); return }
        #expect(id == "a3")
        #expect(ClaudeAdapter.catalog(fromInitialize: payload) == models)
        #expect(ClaudeAdapter.mode(fromInitialize: payload) == "plan")
        #expect(fake.stdinLines() == [first, second, third])
        let settings = FakeLine.settingsResponse(model: "opus", effort: nil)
        var reader = ClaudeAdapter()
        let line = #"{"type":"control_response","response":{"subtype":"success","request_id":"s","response":\#(settings)}}"#
        guard case let .controlResponse(_, .success(applied)) = reader.decode(Data(line.utf8)).first else { Issue.record("no settings"); return }
        #expect(ClaudeAdapter.applied(fromGetSettings: applied).model == "opus")
    }
}
