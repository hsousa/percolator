import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Collects a runner's updates so a test can wait for a particular one.
final class UpdateLog: Sendable {
    let stream: AsyncStream<AgentRunnerUpdate>
    private let continuation: AsyncStream<AgentRunnerUpdate>.Continuation

    init() {
        (stream, continuation) = AsyncStream.makeStream(of: AgentRunnerUpdate.self)
    }

    var reporter: AgentRunner.Reporter {
        { [continuation] update in continuation.yield(update) }
    }
}

extension AsyncStream<AgentRunnerUpdate>.Iterator {
    /// Updates up to and including the first one matching `stop`.
    mutating func collect(until stop: (AgentRunnerUpdate) -> Bool) async -> [AgentRunnerUpdate] {
        var seen: [AgentRunnerUpdate] = []
        while let update = await next() {
            seen.append(update)
            if stop(update) { break }
        }
        return seen
    }
}

@Suite struct AgentRunnerTests {
    static let agent = AgentID(host: HostID(rawValue: "test"), local: "a1")
    static let stamp = Date(timeIntervalSince1970: 1_792_000_000)

    struct Fixture {
        let temp: TempDir
        let fake: FakeClaude
        let hub = ConversationHub()
        let log = UpdateLog()
        let runner: AgentRunner

        init() throws {
            temp = try TempDir()
            fake = try FakeClaude.make(in: temp.url)
            let log = self.log
            runner = AgentRunner(agentID: AgentRunnerTests.agent, hub: hub, now: { AgentRunnerTests.stamp }, report: log.reporter)
        }

        var launch: AgentRunner.Launcher {
            { [fake, temp] in fake.configuration(workspace: temp.url) }
        }

        func start(_ text: String, idleTimeout: Duration = .seconds(60)) async throws {
            try await runner.startTurn(text, idleTimeout: idleTimeout, launch: launch)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aTurnStreamsIntoTheHubAndReportsItsLifecycle() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(FakeLine.textTurn(sessionID: "s1", reply: "Hello"))
        var updates = f.log.stream.makeAsyncIterator()

        try await f.start("hi")
        #expect(await updates.collect { $0 == .turnEnded } == [.turnStarted, .sessionIdentified("s1"), .turnEnded])

        let conversation = f.hub.conversation(Self.agent)
        guard conversation.items.count == 3, case let .user(prompt) = conversation.items[0] else {
            Issue.record("unexpected items \(conversation.items)"); return
        }
        #expect(prompt.text == "hi")
        #expect(conversation.items[1] == .assistant(AssistantMessage(id: "msg_1", parentToolUseID: nil, blocks: [.text("Hello")])))
        #expect(conversation.info?.claudeSessionID == "s1")
        #expect(f.fake.stdinLines() == [#"{"message":{"content":"hi","role":"user"},"type":"user"}"#])
        #expect(await f.runner.isProcessRunning)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func permissionRequestsWaitForAnAnswer() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await",
            FakeLine.initialize(sessionID: "s1"),
            FakeLine.toolUse(id: "t1", command: "ls"),
            FakeLine.permission(requestID: "r1", toolUseID: "t1", command: "ls"),
            "#await",
            FakeLine.toolResult(toolUseID: "t1", content: "a.txt"),
            FakeLine.text("Listed", messageID: "msg_2"),
            FakeLine.result("Listed"),
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("list files")
        #expect(await updates.collect { $0 == .waitingForUser }.last == .waitingForUser)
        #expect(f.hub.conversation(Self.agent).pendingRequests.map(\.id) == ["r1"])

        await #expect(throws: ProtocolError(code: .notFound, message: "No pending request nope")) {
            try await f.runner.respond(to: "nope", with: .allow)
        }
        try await f.runner.respond(to: "r1", with: .allow)
        #expect(await updates.collect { $0 == .turnEnded } == [.resumed, .turnEnded])
        #expect(f.hub.conversation(Self.agent).toolResults["t1"]?.content == "a.txt")
        #expect(f.fake.stdinLines().last
            == #"{"response":{"request_id":"r1","response":{"behavior":"allow","updatedInput":{"command":"ls"}},"subtype":"success"},"type":"control_response"}"#)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aSecondPromptMidTurnIsRejectedAndInterruptReachesClaude() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(["#await", FakeLine.initialize(sessionID: "s1"), "#hang"])
        try await f.start("long task")
        await #expect(throws: ProtocolError.self) { try await f.start("another") }

        await f.runner.interrupt()
        let lines = try await f.fake.waitForStdin(count: 2)
        #expect(lines.count == 2)
        #expect(lines.last?.contains(#""subtype":"interrupt""#) == true)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aCrashMidTurnIsPublishedAndReported() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(["#await", FakeLine.initialize(sessionID: "s1"), "#stderr boom: out of tokens", "#exit 3"])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("go")
        let seen = await updates.collect { if case .exited = $0 { true } else { false } }
        #expect(seen.last == .exited(AgentExit(reason: .crashed, message: "Claude exited with status 3: boom: out of tokens", at: Self.stamp)))
        #expect(f.hub.conversation(Self.agent).items.last == .processExit(ProcessExit(status: 3, signaled: false, message: "boom: out of tokens")))
        #expect(await !f.runner.isProcessRunning)
        #expect(await !f.runner.isInTurn)
    }

    @Test(.timeLimit(.minutes(1)))
    func anIdleProcessIsRetiredAndTheNextPromptRelaunches() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(FakeLine.textTurn(sessionID: "s1", reply: "one"))
        try f.fake.enqueue(FakeLine.textTurn(sessionID: "s1", reply: "two"))
        var updates = f.log.stream.makeAsyncIterator()

        try await f.start("first", idleTimeout: .milliseconds(100))
        #expect(await updates.collect { $0 == .exited(nil) } == [.turnStarted, .sessionIdentified("s1"), .turnEnded, .exited(nil)])
        #expect(await !f.runner.isProcessRunning)

        try await f.start("second")
        #expect(await updates.collect { $0 == .turnEnded }.last == .turnEnded)
        #expect(f.fake.launches().count == 2)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func stopEndsTheProcessAsAnExpectedExit() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(["#await", FakeLine.initialize(sessionID: "s1"), "#hang"])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("go")
        await f.runner.stop()
        #expect(await updates.collect { if case .exited = $0 { true } else { false } }.last == .exited(nil))
        #expect(await !f.runner.isProcessRunning)
    }

    @Test(.timeLimit(.minutes(1)))
    func unsupportedControlRequestsGetAnErrorReply() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await",
            #"{"type":"control_request","request_id":"c1","request":{"subtype":"hook_callback"}}"#,
            "#await",
            FakeLine.result("done"),
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("go")
        _ = await updates.collect { $0 == .turnEnded }
        #expect(f.fake.stdinLines().last
            == #"{"response":{"error":"Percolator doesn't handle hook_callback requests","request_id":"c1","subtype":"error"},"type":"control_response"}"#)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedLaunchLeavesTheRunnerReady() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let missing: AgentRunner.Launcher = {
            ProcessConfiguration(executable: URL(fileURLWithPath: "/nonexistent/claude"), arguments: [], environment: [:], currentDirectory: URL(fileURLWithPath: "/"))
        }
        await #expect(throws: ProtocolError.self) {
            try await f.runner.startTurn("go", idleTimeout: .seconds(60), launch: missing)
        }
        #expect(await !f.runner.isInTurn)
        try f.fake.enqueue(FakeLine.textTurn(sessionID: "s1", reply: "ok"))
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("again")
        #expect(await updates.collect { $0 == .turnEnded }.last == .turnEnded)
        await f.runner.stop()
    }
}

@Suite struct ConversationHubTests {
    static let agent = AgentID(host: HostID(rawValue: "test"), local: "a1")

    @Test func subscribersGetTheSnapshotThenLaterEventsInOrder() async {
        let hub = ConversationHub()
        hub.publish(.userMessage(UserMessage(id: "u1", text: "one", parentToolUseID: nil)), for: Self.agent)
        let (snapshot, events) = hub.subscribe(Self.agent)
        #expect(snapshot.seq == 1)
        #expect(snapshot.conversation.items.count == 1)
        hub.publish(.userMessage(UserMessage(id: "u2", text: "two", parentToolUseID: nil)), for: Self.agent)
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next()?.seq == 2)
    }

    @Test func seedingOnlyFillsAnAgentWithoutState() {
        let hub = ConversationHub()
        var seeded = Conversation()
        seeded.apply(.userMessage(UserMessage(id: "old", text: "from transcript", parentToolUseID: nil)))
        _ = hub.subscribe(Self.agent)
        #expect(!hub.isLoaded(Self.agent))
        hub.seed(Self.agent, with: seeded)
        #expect(hub.isLoaded(Self.agent))
        hub.seed(Self.agent, with: Conversation())
        #expect(hub.conversation(Self.agent) == seeded)
    }

    @Test func aSlowSubscriberIsCutOff() async {
        let hub = ConversationHub()
        let (_, events) = hub.subscribe(Self.agent, capacity: 2)
        for index in 0 ..< 5 {
            hub.publish(.userMessage(UserMessage(id: "u\(index)", text: "x", parentToolUseID: nil)), for: Self.agent)
        }
        var count = 0
        for await _ in events { count += 1 }
        #expect(count == 2)
        #expect(hub.subscriberCount(Self.agent) == 0)
    }
}

@Suite struct FakeClaudeTests {
    @Test(.timeLimit(.minutes(1)))
    func substitutesTheLaunchSessionID() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fake = try FakeClaude.make(in: temp.url)
        try fake.enqueue([FakeLine.initialize()])
        let process = try ManagedProcess.launch(fake.configuration(arguments: ["-p", "--resume", "abc"], workspace: temp.url))
        var lines = process.output.makeAsyncIterator()
        guard case let .line(data)? = await lines.next() else { Issue.record("expected a line"); return }
        #expect(String(decoding: data, as: UTF8.self).contains(#""session_id":"abc""#))
        #expect(fake.launches() == [["-p", "--resume", "abc"]])
        await process.terminate()
    }
}
