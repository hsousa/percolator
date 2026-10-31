import Foundation
import PercolatorProtocol
@testable import PercolatorCore
import Synchronization
import Testing

/// What a `StubConnection` was asked to build, in order.
final class StubCalls: Sendable {
    private let calls = Mutex<[String]>([])

    func record(_ call: String) {
        calls.withLock { $0.append(call) }
    }

    var all: [String] { calls.withLock { $0 } }
}

/// A `ProviderConnection` the runner can be driven through without knowing it is not Claude's: it forwards prompts,
/// decoding and parsing to `ClaudeConnection` (so `FakeClaude` scenarios still work), but chooses its own capabilities and
/// handshake, encodes its own rejections and handshake messages, and decodes two marker lines of its own.
struct StubConnection: ProviderConnection {
    static let unsupportedLine = #"{"stub":"unsupported"}"#
    static let unknownLine = #"{"stub":"unknown"}"#

    let capabilities: ProviderCapabilities
    let handshakeKinds: [ProviderRequestKind]
    let calls: StubCalls
    /// Claims live settings but encodes no request for any change (`setting` answers nil).
    let encodesNoSetting: Bool
    private var inner = ClaudeConnection()

    init(liveSettings: Bool = true, handshake: [ProviderRequestKind] = [], encodesNoSetting: Bool = false, calls: StubCalls = StubCalls()) {
        self.encodesNoSetting = encodesNoSetting
        capabilities = ProviderCapabilities(liveSettings: liveSettings, backgroundTasks: false, askQuestion: false)
        handshakeKinds = handshake
        self.calls = calls
    }

    mutating func decode(line: Data) -> [ProviderOutput] {
        switch String(decoding: line, as: UTF8.self) {
        case Self.unsupportedLine: [.unsupportedControlRequest(id: "stub-req", subtype: "mystery")]
        case Self.unknownLine: [.event(.unrecognized(.string("stub")))]
        default: inner.decode(line: line)
        }
    }

    func prompt(text: String) -> Data { inner.prompt(text: text) }
    func interrupt() -> Data { inner.interrupt() }
    func respond(requestID: String, decision: PermissionDecision, input: JSONValue) -> Data {
        inner.respond(requestID: requestID, decision: decision, input: input)
    }

    func rejectUnsupported(requestID: String, message: String) -> Data {
        calls.record("reject \(requestID)")
        return Data(#"{"message":"\#(message)","request_id":"\#(requestID)","stub":"rejected"}"#.utf8 + [0x0A])
    }

    func stopTask(id: String) -> Data { inner.stopTask(id: id) }

    func handshake(newRequestID: () async -> String) async -> [HandshakeRequest] {
        var requests: [HandshakeRequest] = []
        for kind in handshakeKinds {
            let id = await newRequestID()
            requests.append(HandshakeRequest(kind: kind, requestID: id, message: Data(Self.handshakeLine(kind, id: id).utf8 + [0x0A])))
        }
        return requests
    }

    static func handshakeLine(_ kind: ProviderRequestKind, id: String) -> String {
        #"{"request_id":"\#(id)","stub":"handshake-\#(kind)"}"#
    }

    func setting(_ change: SettingChange, requestID: String) -> Data? {
        calls.record("setting \(change)")
        return capabilities.liveSettings && !encodesNoSetting ? inner.setting(change, requestID: requestID) : nil
    }

    func parse(_ response: ProviderResponse, for kind: ProviderRequestKind) -> ParsedResponse {
        inner.parse(response, for: kind)
    }

    func isValidConversationID(_ id: String) -> Bool { inner.isValidConversationID(id) }
    func isAuthFailure(resultText: String) -> Bool { inner.isAuthFailure(resultText: resultText) }
    func isAuthFailure(stderr: String) -> Bool { inner.isAuthFailure(stderr: stderr) }
}

/// `AgentRunner` goes through its `ProviderConnection` only: capabilities, unhandled output, the handshake's order and
/// request correlation, driven through a stub connection over `FakeClaude`.
@Suite struct AgentRunnerStubConnectionTests {
    static let sessionID = "00000000-0000-4000-8000-000000000001"
    static let promptLine = #"{"message":{"content":"hi","role":"user"},"type":"user"}"#

    struct Fixture {
        let temp: TempDir
        let fake: FakeClaude
        let hub = ConversationHub()
        let log = UpdateLog(includeStatus: true)
        let calls = StubCalls()
        let runner: AgentRunner

        init(
            liveSettings: Bool = true, handshake: [ProviderRequestKind] = [], encodesNoSetting: Bool = false, controlTimeout: Duration = .seconds(10)) throws {
            temp = try TempDir()
            fake = try FakeClaude.make(in: temp.url)
            let calls = calls
            runner = AgentRunner(
                agentID: AgentRunnerTests.agent, hub: hub, controlTimeout: controlTimeout,
                makeConnection: { StubConnection(liveSettings: liveSettings, handshake: handshake, encodesNoSetting: encodesNoSetting, calls: calls) },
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
            (fake.configuration(workspace: url), picked)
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
            (fake.configuration(workspace: url), picked)
        })
        _ = await updates.collect { $0.endsTurn }
        #expect(f.fake.launches().count == 2)
        await f.runner.stop()
    }

    // (b)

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
        let opus = ClaudeModel(value: "opus", displayName: "Opus")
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
