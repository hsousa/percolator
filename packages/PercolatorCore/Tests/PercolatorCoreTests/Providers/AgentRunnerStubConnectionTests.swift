import Foundation
import PercolatorProtocol
@testable import PercolatorCore
import Synchronization
import Testing

/// What a `StubConnection` was asked to build, in order.
final class StubCalls: Sendable {
    private let calls = Mutex<[String]>([])
    private let prompts = Mutex<[TurnRequest]>([])

    func record(_ call: String) {
        calls.withLock { $0.append(call) }
    }

    func record(_ turn: TurnRequest) {
        prompts.withLock { $0.append(turn) }
    }

    var all: [String] { calls.withLock { $0 } }
    /// Every prompt asked for, in order.
    var turns: [TurnRequest] { prompts.withLock { $0 } }
}

/// One handshake step a `StubConnection` sends.
enum StubStep: Sendable {
    case request(ProviderRequestKind, awaited: Bool, timeout: Duration?)
    /// `first`, then `otherwise` if the provider refuses it (`HandshakeStep.fallback`).
    case fallback(ProviderRequestKind, otherwise: ProviderRequestKind, timeout: Duration?)
    case notify
}

/// A `ProviderConnection` the runner can be driven through without knowing it is not Claude's: it forwards prompts,
/// decoding and parsing to `ClaudeConnection` (so `FakeClaude` scenarios still work), but chooses its own capabilities and
/// handshake, encodes its own rejections and handshake messages, and decodes two marker lines of its own. A `threadStart`
/// or `threadResume` answer parses as `threadReady` with `reportedThreadID` (`threadID` unless given). An error answer is
/// marked as the provider's refusal (`ProviderFailure.refused`) unless `marksRefusals` is off, and one whose message starts
/// with `conflict` as a conflict too (`ProviderFailure.conflict`).
struct StubConnection: ProviderConnection {
    static let unsupportedLine = #"{"stub":"unsupported"}"#
    static let unknownLine = #"{"stub":"unknown"}"#
    static let notifyLine = #"{"stub":"notify"}"#
    static let threadID = "00000000-0000-4000-8000-0000000000aa"

    let capabilities: ProviderCapabilities
    let steps: [StubStep]
    let calls: StubCalls
    /// Claims live settings but encodes no request for any change (`setting` answers nil).
    let encodesNoSetting: Bool
    /// The id a `threadStart` answer reports.
    let reportedThreadID: String
    let marksRefusals: Bool
    private var inner = ClaudeConnection()

    /// `handshake` kinds are sent as requests nobody awaits; `steps`, when given, replace them.
    init(
        liveSettings: Bool = true, handshake: [ProviderRequestKind] = [], steps: [StubStep]? = nil, settingsPerTurn: Bool = false,
        answersPrompts: Bool = false, encodesNoSetting: Bool = false, threadID: String = Self.threadID, marksRefusals: Bool = true,
        calls: StubCalls = StubCalls()
    ) {
        self.encodesNoSetting = encodesNoSetting
        self.marksRefusals = marksRefusals
        reportedThreadID = threadID
        capabilities = ProviderCapabilities(
            liveSettings: liveSettings, backgroundTasks: false, askQuestion: false, settingsPerTurn: settingsPerTurn, answersPrompts: answersPrompts)
        self.steps = steps ?? handshake.map { .request($0, awaited: false, timeout: nil) }
        self.calls = calls
    }

    var displayName: String { "Stub" }

    mutating func decode(line: Data) -> [ProviderOutput] {
        switch String(decoding: line, as: UTF8.self) {
        case Self.unsupportedLine: [.unsupportedControlRequest(id: "stub-req", subtype: "mystery")]
        case Self.unknownLine: [.event(.unrecognized(.string("stub")))]
        default:
            inner.decode(line: line).map { output in
                guard marksRefusals, case let .controlResponse(id, .failure(failure)) = output else { return output }
                var refusal = failure
                refusal.refused = true
                refusal.conflict = failure.message.hasPrefix("conflict")
                return .controlResponse(requestID: id, result: .failure(refusal))
            }
        }
    }

    func prompt(_ turn: TurnRequest) -> Data {
        calls.record(turn)
        return inner.prompt(turn)
    }

    func interrupt() -> Data { inner.interrupt() }
    func respond(requestID: String, decision: PermissionDecision, input: JSONValue) -> Data {
        inner.respond(requestID: requestID, decision: decision, input: input)
    }

    func rejectUnsupported(requestID: String, message: String) -> Data {
        calls.record("reject \(requestID)")
        return Data(#"{"message":"\#(message)","request_id":"\#(requestID)","stub":"rejected"}"#.utf8 + [0x0A])
    }

    func stopTask(id: String) -> Data { inner.stopTask(id: id) }

    func handshake(_ context: HandshakeContext, newRequestID: () async -> String) async -> [HandshakeStep] {
        var built: [HandshakeStep] = []
        for step in steps {
            switch step {
            case .notify:
                built.append(.notify(Data(Self.notifyLine.utf8 + [0x0A])))
            case let .request(kind, awaited, timeout):
                built.append(.request(await request(kind, newRequestID: newRequestID), awaited: awaited, timeout: timeout))
            case let .fallback(first, otherwise, timeout):
                let first = await request(first, newRequestID: newRequestID)
                built.append(.fallback(first, otherwise: await request(otherwise, newRequestID: newRequestID), timeout: timeout))
            }
        }
        return built
    }

    private func request(_ kind: ProviderRequestKind, newRequestID: () async -> String) async -> HandshakeRequest {
        let id = await newRequestID()
        return HandshakeRequest(kind: kind, requestID: id, message: Data(Self.handshakeLine(kind, id: id).utf8 + [0x0A]))
    }

    static func handshakeLine(_ kind: ProviderRequestKind, id: String) -> String {
        #"{"request_id":"\#(id)","stub":"handshake-\#(kind)"}"#
    }

    func setting(_ change: ProviderSettingChange, requestID: String) -> Data? {
        calls.record("setting \(change)")
        return capabilities.liveSettings && !encodesNoSetting ? inner.setting(change, requestID: requestID) : nil
    }

    func parse(_ response: ProviderResponse, for kind: ProviderRequestKind) -> ParsedResponse {
        kind == .threadStart || kind == .threadResume ? .threadReady(id: reportedThreadID, model: "stub-model", effort: nil, permissionMode: nil) : inner.parse(response, for: kind)
    }

    func isValidConversationID(_ id: String) -> Bool { inner.isValidConversationID(id) }
    func isAuthFailure(resultText: String) -> Bool { inner.isAuthFailure(resultText: resultText) }
    func isAuthFailure(stderr: String) -> Bool { inner.isAuthFailure(stderr: stderr) }
}

/// `AgentRunner` goes through its `ProviderConnection` only: capabilities, unhandled output, the handshake's order and
/// request correlation, driven through a stub connection over `FakeClaude`.
@Suite(.timeLimit(.minutes(1))) struct AgentRunnerStubConnectionTests {
    static let sessionID = "00000000-0000-4000-8000-000000000001"
    static let promptLine = #"{"message":{"content":"hi","role":"user"},"type":"user"}"#

    struct Fixture {
        let temp: TempDir
        let fake: FakeClaude
        let hub = ConversationHub()
        let log = UpdateLog(includeStatus: true)
        let calls = StubCalls()
        let turnLog: TurnLog
        let runner: AgentRunner

        init(
            liveSettings: Bool = true, handshake: [ProviderRequestKind] = [], steps: [StubStep]? = nil, settingsPerTurn: Bool = false,
            answersPrompts: Bool = false, encodesNoSetting: Bool = false, threadID: String = StubConnection.threadID,
            marksRefusals: Bool = true, controlTimeout: Duration = .seconds(10)
        ) throws {
            temp = try TempDir()
            fake = try FakeClaude.make(in: temp.url)
            turnLog = TurnLog(directory: temp.url.appending(path: "turns", directoryHint: .isDirectory))
            let calls = calls
            runner = AgentRunner(
                agentID: AgentRunnerTests.agent, hub: hub, turnLog: turnLog, controlTimeout: controlTimeout,
                makeConnection: {
                    StubConnection(
                        liveSettings: liveSettings, handshake: handshake, steps: steps, settingsPerTurn: settingsPerTurn,
                        answersPrompts: answersPrompts, encodesNoSetting: encodesNoSetting, threadID: threadID, marksRefusals: marksRefusals,
                        calls: calls)
                },
                report: log.reporter
            )
        }

        func start(_ text: String) async throws {
            try await runner.startTurn(text, idleTimeout: .seconds(60), launch: { [fake, temp] in fake.configuration(workspace: temp.url) })
        }
    }

    // (a)

    @Test(.timeLimit(.minutes(1)))
    func withoutLiveSettingsAChangeSendsNothingAndAppliesAtTheNextLaunch() async throws {
        let f = try Fixture(liveSettings: false)
        defer { f.temp.remove() }
        try f.fake.enqueue(["#await", FakeLine.initialize(sessionID: Self.sessionID), FakeLine.result("ok"), "#hang"])
        try f.fake.enqueue(FakeLine.textTurn(sessionID: Self.sessionID, reply: "again"))
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        _ = await updates.collect { $0.endsTurn }

        // Not applied live: the idle process is retired so the next launch carries it.
        let picked = AgentSettings(model: "opus", permissionMode: "plan")
        let reconciled = await f.runner.reconcile(to: picked)
        #expect(reconciled.running)
        #expect(!reconciled.applied)
        _ = await updates.collect { $0 == .exited(nil) }
        #expect(await !f.runner.isProcessRunning)
        #expect(f.fake.stdinLines() == [Self.promptLine])
        #expect(!f.calls.all.contains { $0.hasPrefix("setting") })

        // The relaunch is given the picked settings; the runner then holds them as the process's own.
        try await f.runner.startTurn("again", idleTimeout: .seconds(60), launchWithSettings: { [fake = f.fake, url = f.temp.url] in
            LaunchPlan(configuration: fake.configuration(workspace: url), settings: picked, conversation: .new(id: nil))
        })
        _ = await updates.collect { $0.endsTurn }
        #expect(f.fake.launches().count == 2)
        let after = await f.runner.reconcile(to: picked)
        #expect(after == AgentRunner.Reconciled(running: true, previous: picked, applied: true))
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aLiveConnectionThatEncodesNoSettingFailsTheChangeAndAppliesAtTheNextLaunch() async throws {
        let f = try Fixture(liveSettings: true, encodesNoSetting: true)
        defer { f.temp.remove() }
        try f.fake.enqueue(["#await", FakeLine.initialize(sessionID: Self.sessionID), FakeLine.result("ok"), "#hang"])
        try f.fake.enqueue(FakeLine.textTurn(sessionID: Self.sessionID, reply: "again"))
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        _ = await updates.collect { $0.endsTurn }

        let picked = AgentSettings(model: "opus", permissionMode: "plan")
        let reconciled = await f.runner.reconcile(to: picked)
        #expect(reconciled.running)
        #expect(!reconciled.applied)
        // Asked, nothing written, and the idle process retired so the next launch carries the pick.
        _ = await updates.collect { $0 == .exited(nil) }
        #expect(await !f.runner.isProcessRunning)
        #expect(f.calls.all.contains { $0.hasPrefix("setting") })
        #expect(f.fake.stdinLines() == [Self.promptLine])

        try await f.runner.startTurn("again", idleTimeout: .seconds(60), launchWithSettings: { [fake = f.fake, url = f.temp.url] in
            LaunchPlan(configuration: fake.configuration(workspace: url), settings: picked, conversation: .new(id: nil))
        })
        _ = await updates.collect { $0.endsTurn }
        #expect(f.fake.launches().count == 2)
        await f.runner.stop()
    }

    // (b)

    /// Only a provider with background tasks wakes on its own (#484): an idle session start from one without them (Codex)
    /// starts no turn, so nothing holds the runner and its stray result ends nothing.
    @Test(.timeLimit(.minutes(1)))
    func withoutBackgroundTasksAnIdleSessionStartIsNoTurn() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.sessionID), FakeLine.result("ok"),
            FakeLine.initialize(sessionID: Self.sessionID), FakeLine.text("stray", messageID: "msg_2"), "#waitfile go", FakeLine.wokenResult("stray"),
            "#await", FakeLine.result("next"),
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        _ = await updates.collect { $0.endsTurn }
        #expect(await TerminalProbe.eventually { f.hub.conversation(AgentRunnerTests.agent).items.contains { if case .assistant = $0 { true } else { false } } })
        #expect(await !f.runner.isInTurn)
        try f.fake.touch("go")
        try await f.start("next")
        let next = await updates.collect { $0.endsTurn }
        #expect(!next.contains(.quietTurnStarted) && !next.contains(.quietTurnEnded))
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func unhandledOutputIsRejectedOrIgnoredWithoutEndingTheTurn() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.sessionID),
            StubConnection.unknownLine, StubConnection.unsupportedLine,
            // Reads the rejection, so it is in the log before the turn ends.
            "#control-silent",
            FakeLine.result("ok"), "#hang",
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        let seen = await updates.collect { $0.endsTurn }
        #expect(seen.filter(\.endsTurn) == [.turnEnded(succeeded: true)])
        #expect(!seen.contains { if case .exited = $0 { true } else { false } })
        #expect(f.calls.all == ["reject stub-req"])
        #expect(f.fake.stdinLines() == [
            Self.promptLine,
            #"{"message":"Percolator doesn't handle mystery requests","request_id":"stub-req","stub":"rejected"}"#,
        ])
        #expect(await f.runner.isProcessRunning)
        await f.runner.stop()
    }

    // (c)

    @Test(.timeLimit(.minutes(1)))
    func theHandshakeIsWrittenInTheConnectionsOrderAndEachAnswerParsedByItsKind() async throws {
        let f = try Fixture(handshake: [.getSettings, .initialize])
        defer { f.temp.remove() }
        let opus = ModelInfo(value: "opus", displayName: "Opus")
        try f.fake.enqueue([
            "#control " + FakeLine.settingsResponse(model: "opus", effort: "high"),
            "#control " + FakeLine.initializeResponse(models: [opus], mode: "auto"),
            "#await", FakeLine.initialize(sessionID: Self.sessionID), FakeLine.result("ok"),
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        _ = await updates.collect(containing: [
            .turnEnded(succeeded: true),
            .catalog([opus]),
            .effective(AgentSettings(model: "opus", effort: "high")),
            .effective(AgentSettings(permissionMode: "auto")),
        ])
        #expect(f.fake.stdinLines() == [
            StubConnection.handshakeLine(.getSettings, id: "percolator-ctl-1"),
            StubConnection.handshakeLine(.initialize, id: "percolator-ctl-2"),
            Self.promptLine,
        ])
        await f.runner.stop()
    }

    // (d)

    @Test(.timeLimit(.minutes(1)))
    func anAnswerForAnUnknownIDIsDropped() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let stray = #"{"type":"control_response","response":{"subtype":"error","request_id":"percolator-ctl-99","error":"stray"}}"#
        let answer = #"{"type":"control_response","response":{"subtype":"success","request_id":"percolator-ctl-1","response":{}}}"#
        // The stray arrives while the model request (ctl-1) is open; a channel that gave it to the oldest open request
        // would fail the apply before ctl-1's own answer comes.
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.sessionID), FakeLine.result("ok"),
            "#control-silent", stray, answer,
            "#control " + FakeLine.settingsResponse(model: "haiku", effort: nil), "#hang",
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        _ = await updates.collect { $0.endsTurn }
        #expect(await f.runner.apply(AgentSettings(model: "haiku")))
        _ = await updates.collect(containing: [.effective(AgentSettings(model: "haiku"))])
        #expect(await f.runner.isProcessRunning)
        #expect(f.calls.all == ["setting model(\"haiku\")", "setting getSettings"])
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnansweredChangeTimesOutAndRetiresTheProcess() async throws {
        let f = try Fixture(controlTimeout: .milliseconds(200))
        defer { f.temp.remove() }
        try f.fake.enqueue(["#await", FakeLine.initialize(sessionID: Self.sessionID), FakeLine.result("ok"), "#control-silent", "#hang"])
        try f.fake.enqueue(FakeLine.textTurn(sessionID: Self.sessionID, reply: "again"))
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        _ = await updates.collect { $0.endsTurn }

        #expect(await !f.runner.apply(AgentSettings(model: "haiku")))
        _ = await updates.collect { $0 == .exited(nil) }
        #expect(await !f.runner.isProcessRunning)

        try await f.start("again")
        _ = await updates.collect { $0.endsTurn }
        #expect(f.fake.launches().count == 2)
        await f.runner.stop()
    }
}
