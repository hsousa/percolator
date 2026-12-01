import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Collects a runner's updates so a test can wait for a particular one.
/// Status updates (usage, context, catalog, effective settings) are left out unless `includeStatus`, so lifecycle tests
/// see only the turn's lifecycle.
final class UpdateLog: Sendable {
    let stream: AsyncStream<AgentRunnerUpdate>
    private let continuation: AsyncStream<AgentRunnerUpdate>.Continuation
    private let includeStatus: Bool

    init(includeStatus: Bool = false) {
        self.includeStatus = includeStatus
        (stream, continuation) = AsyncStream.makeStream(of: AgentRunnerUpdate.self)
    }

    var reporter: AgentRunner.Reporter {
        { [continuation, includeStatus] update in
            if includeStatus || !update.isStatus { continuation.yield(update) }
        }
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

@Suite(.timeLimit(.minutes(1))) struct AgentRunnerTests {
    static let agent = AgentID(host: HostID(rawValue: "test"), local: "a1")
    static let stamp = Date(timeIntervalSince1970: 1_792_000_000)

    struct Fixture {
        let temp: TempDir
        let fake: FakeClaude
        let hub = ConversationHub()
        let log: UpdateLog
        let runner: AgentRunner

        init() throws {
            log = UpdateLog()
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
        try f.fake.enqueue(FakeLine.textTurn(sessionID: "00000000-0000-4000-8000-000000000001", reply: "Hello"))
        var updates = f.log.stream.makeAsyncIterator()

        try await f.start("hi")
        #expect(await updates.collect { $0.endsTurn } == [.turnStarted, .sessionIdentified("00000000-0000-4000-8000-000000000001"), .turnEnded(succeeded: true)])

        let conversation = f.hub.conversation(Self.agent)
        guard conversation.items.count == 3, case let .user(prompt) = conversation.items[0] else {
            Issue.record("unexpected items \(conversation.items)"); return
        }
        #expect(prompt.text == "hi")
        #expect(prompt.sentAt == Self.stamp)
        #expect(conversation.items[1] == .assistant(AssistantMessage(id: "msg_1", parentToolUseID: nil, blocks: [.text("Hello")])))
        #expect(conversation.info?.conversationID == "00000000-0000-4000-8000-000000000001")
        #expect(f.fake.userLines() == [#"{"message":{"content":"hi","role":"user"},"type":"user"}"#])
        #expect(await f.runner.isProcessRunning)
        await f.runner.stop()
    }

    /// #644: the agent's process runs at utility QoS (its builds and tools inherit it), below the daemon's request
    /// handling, whatever the launcher's configuration says. Started at user-initiated priority, so a spawn that merely
    /// inherited the runner's thread QoS would read higher.
    @Test(.timeLimit(.minutes(1)))
    func theAgentProcessRunsAtUtilityQoS() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(FakeLine.textTurn(sessionID: "00000000-0000-4000-8000-000000000001", reply: "Hello"))
        var updates = f.log.stream.makeAsyncIterator()
        try await withThrowingTaskGroup { group in
            group.addTask(priority: .userInitiated) { try await f.start("hi") }
            try await group.waitForAll()
        }
        _ = await updates.collect { $0.endsTurn }
        let pid = try #require(await f.runner.processID)
        #expect(SchedulingPriority.of(pid) == SchedulingPriority.utility)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func permissionRequestsWaitForAnAnswer() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await",
            FakeLine.initialize(sessionID: "00000000-0000-4000-8000-000000000001"),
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
        #expect(await updates.collect { $0.endsTurn } == [.pendingRequest(nil), .resumed, .turnEnded(succeeded: true)])
        #expect(f.hub.conversation(Self.agent).toolResults["t1"]?.content == "a.txt")
        #expect(f.fake.stdinLines().last
            == #"{"response":{"request_id":"r1","response":{"behavior":"allow","updatedInput":{"command":"ls"}},"subtype":"success"},"type":"control_response"}"#)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aSecondPromptMidTurnIsRejectedAndInterruptReachesClaude() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(["#await", FakeLine.initialize(sessionID: "00000000-0000-4000-8000-000000000001"), "#hang"])
        try await f.start("long task")
        await #expect(throws: ProtocolError.self) { try await f.start("another") }

        await f.runner.interrupt()
        // initialize, get_settings, the prompt, the interrupt.
        let lines = try await f.fake.waitForStdin(count: 4)
        #expect(lines.count == 4)
        #expect(lines.last?.contains(#""subtype":"interrupt""#) == true)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aCrashMidTurnIsPublishedAndReported() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(["#await", FakeLine.initialize(sessionID: "00000000-0000-4000-8000-000000000001"), "#stderr boom: out of tokens", "#exit 3"])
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
        try f.fake.enqueue(FakeLine.textTurn(sessionID: "00000000-0000-4000-8000-000000000001", reply: "one"))
        try f.fake.enqueue(FakeLine.textTurn(sessionID: "00000000-0000-4000-8000-000000000001", reply: "two"))
        var updates = f.log.stream.makeAsyncIterator()

        try await f.start("first", idleTimeout: .milliseconds(100))
        #expect(await updates.collect { $0 == .exited(nil) } == [.turnStarted, .sessionIdentified("00000000-0000-4000-8000-000000000001"), .turnEnded(succeeded: true), .exited(nil)])
        #expect(await !f.runner.isProcessRunning)

        try await f.start("second")
        #expect(await updates.collect { $0.endsTurn }.last == .turnEnded(succeeded: true))
        #expect(f.fake.launches().count == 2)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func stopEndsTheProcessAsAnExpectedExit() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(["#await", FakeLine.initialize(sessionID: "00000000-0000-4000-8000-000000000001"), "#hang"])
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
        _ = await updates.collect { $0.endsTurn }
        #expect(f.fake.stdinLines().last
            == #"{"response":{"error":"Percolator doesn't handle hook_callback requests","request_id":"c1","subtype":"error"},"type":"control_response"}"#)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppingWhileAPermissionIsPendingClosesTheConversation() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: "00000000-0000-4000-8000-000000000001"),
            FakeLine.toolUse(id: "t1", command: "ls"), FakeLine.permission(requestID: "r1", toolUseID: "t1", command: "ls"), "#hang",
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("list")
        _ = await updates.collect { $0 == .waitingForUser }
        #expect(f.hub.conversation(Self.agent).pendingRequests.map(\.id) == ["r1"])

        await f.runner.stop()
        let conversation = f.hub.conversation(Self.agent)
        #expect(conversation.pendingRequests.isEmpty)
        guard case let .turnResult(result)? = conversation.items.last else { Issue.record("expected a terminal item, got \(String(describing: conversation.items.last))"); return }
        #expect(result.isError && result.subtype == "stopped")
        await #expect(throws: ProtocolError(code: .notFound, message: "No pending request r1")) {
            try await f.runner.respond(to: "r1", with: .allow)
        }
        #expect(await updates.collect { $0 == .exited(nil) }.last == .exited(nil))
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppingMidTurnEndsTheStreamedTurnButStoppingAnIdleAgentAddsNothing() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(["#await", FakeLine.initialize(sessionID: "00000000-0000-4000-8000-000000000001"), FakeLine.text("partial"), "#hang"])
        try await f.start("go")
        _ = await waitFor { f.hub.conversation(Self.agent).items.count >= 2 }
        await f.runner.stop()
        #expect(f.hub.conversation(Self.agent).items.last == .turnResult(TurnResult(isError: true, subtype: "stopped", text: "Stopped by Percolator", durationMs: nil, costUSD: nil, endedAt: Self.stamp)))

        let idle = try Fixture()
        defer { idle.temp.remove() }
        try idle.fake.enqueue(FakeLine.textTurn(sessionID: "00000000-0000-4000-8000-000000000001", reply: "ok"))
        var updates = idle.log.stream.makeAsyncIterator()
        try await idle.start("hi")
        _ = await updates.collect { $0.endsTurn }
        let before = idle.hub.conversation(Self.agent).items.count
        await idle.runner.stop()
        #expect(idle.hub.conversation(Self.agent).items.count == before)
    }

    @Test(.timeLimit(.minutes(1)))
    func stopReturnsPromptlyWhenADescendantEscapedTheGroupAndHoldsStdout() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(["#await", FakeLine.initialize(sessionID: "00000000-0000-4000-8000-000000000001"), "#holder 600", "#hang"])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("go")
        let holder = try await f.fake.waitForHolder()
        defer { kill(holder, SIGKILL) }

        // The holder outlives the test's time limit, so only the bounded drain can end `stop` in time: no wall-clock bound
        // to trip on a loaded machine (#461); a regression is a time-limit failure, not a hang.
        let runner = f.runner
        #expect(await untilCancelled { await runner.stop() } != nil, "stop waited on the escaped holder")
        #expect(await updates.collect { $0 == .exited(nil) }.last == .exited(nil))
        #expect(await !f.runner.isProcessRunning)
        #expect(kill(holder, 0) == 0, "the escaped holder is still alive, so only the bounded drain ended the reader")
    }

    @Test(.timeLimit(.minutes(1)))
    func aLaunchFailureIsReportedThroughTheOrderedQueue() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let missing: AgentRunner.Launcher = {
            ProcessConfiguration(executable: URL(fileURLWithPath: "/nonexistent/claude"), arguments: [], environment: [:], currentDirectory: URL(fileURLWithPath: "/"))
        }
        var updates = f.log.stream.makeAsyncIterator()
        await #expect(throws: ProtocolError.self) { try await f.runner.startTurn("go", idleTimeout: .seconds(60), launch: missing) }
        let seen = await updates.collect { if case .exited = $0 { true } else { false } }
        guard case let .exited(exit?) = seen.last else { Issue.record("expected a launch failure, got \(seen)"); return }
        #expect(exit.reason == .launchFailed)
        #expect(seen.count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSessionIDThatIsNotAUUIDIsNotReported() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(FakeLine.textTurn(sessionID: "--evil", reply: "ok"))
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        #expect(await updates.collect { $0.endsTurn } == [.turnStarted, .turnEnded(succeeded: true)])
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func allowingAHugePermissionEchoesTheOriginalInputNotTheCappedCopy() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let command = String(repeating: "z", count: 200_000)
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: "00000000-0000-4000-8000-000000000001"),
            FakeLine.permission(requestID: "r1", toolUseID: "t1", command: command), "#await", FakeLine.result("done"),
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("go")
        _ = await updates.collect { $0 == .waitingForUser }
        let shown = f.hub.conversation(Self.agent).pendingRequests.first?.input["command"]?.stringValue ?? ""
        #expect(shown.count < 40_000)
        try await f.runner.respond(to: "r1", with: .allow)
        let lines = try await f.fake.waitForStdin(count: 4)
        #expect(lines.last?.contains(command) == true)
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
        try f.fake.enqueue(FakeLine.textTurn(sessionID: "00000000-0000-4000-8000-000000000001", reply: "ok"))
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("again")
        #expect(await updates.collect { $0.endsTurn }.last == .turnEnded(succeeded: true))
        await f.runner.stop()
    }
}

/// Records every update in delivery order, and can make the reporter slow for chosen updates so that
/// reentrant calls get a chance to interleave with delivery.
final class OrderedLog: Sendable {
    private let seen = Mutex<[AgentRunnerUpdate]>([])
    let slowOn: @Sendable (AgentRunnerUpdate) -> Bool

    init(slowOn: @escaping @Sendable (AgentRunnerUpdate) -> Bool = { _ in false }) { self.slowOn = slowOn }

    var updates: [AgentRunnerUpdate] { seen.withLock { $0 } }

    /// Status updates are not recorded: these tests pin the lifecycle's order.
    var reporter: AgentRunner.Reporter {
        { [self] update in
            if update.isStatus { return }
            if slowOn(update) { try? await Task.sleep(for: .milliseconds(150)) }
            seen.withLock { $0.append(update) }
        }
    }

    /// Waits (bounded) until at least `count` updates were reported; records an issue on timeout.
    func wait(for count: Int, sourceLocation: SourceLocation = #_sourceLocation) async {
        let reached = await TerminalProbe.eventually { self.updates.count >= count }
        if !reached { Issue.record("expected \(count) updates, got \(updates)", sourceLocation: sourceLocation) }
    }
}

@Suite(.timeLimit(.minutes(1))) struct AgentRunnerOrderingTests {
    static let agent = AgentRunnerTests.agent

    func make(_ log: OrderedLog, idleClock: any Clock<Duration> = ContinuousClock()) throws -> (TempDir, FakeClaude, AgentRunner, AgentRunner.Launcher) {
        let temp = try TempDir()
        let fake = try FakeClaude.make(in: temp.url)
        let runner = AgentRunner(agentID: Self.agent, hub: ConversationHub(), idleClock: idleClock, report: log.reporter)
        return (temp, fake, runner, { [fake, temp] in fake.configuration(workspace: temp.url) })
    }

    /// Waits (bounded) for `condition`; records an issue on timeout so a regression fails instead of hanging.
    func waitUntil(sourceLocation: SourceLocation = #_sourceLocation, _ condition: @Sendable () async -> Bool) async {
        if !(await TerminalProbe.eventually(condition)) { Issue.record("condition never held", sourceLocation: sourceLocation) }
    }

    @Test(.timeLimit(.minutes(1)))
    func concurrentStartsYieldExactlyOneSessionBusy() async throws {
        let log = OrderedLog()
        let (temp, fake, runner, launch) = try make(log)
        defer { temp.remove() }
        try fake.enqueue(["#await", FakeLine.initialize(sessionID: "00000000-0000-4000-8000-000000000001"), "#hang"])
        let first = Task { try await runner.startTurn("a", idleTimeout: .seconds(60), launch: launch) }
        let second = Task { try await runner.startTurn("b", idleTimeout: .seconds(60), launch: launch) }
        let results = [await first.result, await second.result]
        let failures = results.compactMap { result -> ProtocolError? in
            if case .failure(let error) = result { error as? ProtocolError } else { nil }
        }
        #expect(failures.map(\.code) == [.sessionBusy])
        _ = try await fake.waitForStdin(count: 3)
        #expect(fake.launches().count == 1)
        await runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aPromptRightAfterTurnEndedIsReportedAfterIt() async throws {
        let log = OrderedLog(slowOn: { $0.endsTurn })
        let (temp, fake, runner, launch) = try make(log)
        defer { temp.remove() }
        try fake.enqueue(["#await", FakeLine.initialize(sessionID: "00000000-0000-4000-8000-000000000001"), FakeLine.result("a"), "#await", FakeLine.result("b")])
        try await runner.startTurn("one", idleTimeout: .seconds(60), launch: launch)
        await waitUntil { await !runner.isInTurn }
        try await runner.startTurn("two", idleTimeout: .seconds(60), launch: launch)
        await log.wait(for: 5)
        #expect(log.updates == [.turnStarted, .sessionIdentified("00000000-0000-4000-8000-000000000001"), .turnEnded(succeeded: true), .turnStarted, .turnEnded(succeeded: true)])
        await runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aPromptRightAfterACrashIsReportedAfterTheExit() async throws {
        let log = OrderedLog(slowOn: { if case .exited = $0 { true } else { false } })
        let (temp, fake, runner, launch) = try make(log)
        defer { temp.remove() }
        try fake.enqueue(["#await", "#exit 3"])
        try fake.enqueue(FakeLine.textTurn(sessionID: "00000000-0000-4000-8000-000000000002", reply: "back"))
        try await runner.startTurn("one", idleTimeout: .seconds(60), launch: launch)
        await waitUntil { await !runner.isInTurn }
        try await runner.startTurn("two", idleTimeout: .seconds(60), launch: launch)
        await log.wait(for: 5)
        let updates = log.updates
        guard updates.count == 5, case .exited(let exit) = updates[1] else { Issue.record("unexpected \(updates)"); return }
        #expect(exit?.reason == .crashed)
        #expect(updates[0] == .turnStarted)
        #expect(Array(updates[2...]) == [.turnStarted, .sessionIdentified("00000000-0000-4000-8000-000000000002"), .turnEnded(succeeded: true)])
        await runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aPromptRightAfterAnIdleRetirementIsReportedAfterTheExit() async throws {
        let log = OrderedLog(slowOn: { $0 == .exited(nil) })
        let (temp, fake, runner, launch) = try make(log)
        defer { temp.remove() }
        try fake.enqueue(FakeLine.textTurn(sessionID: "00000000-0000-4000-8000-000000000001", reply: "one"))
        try fake.enqueue(FakeLine.textTurn(sessionID: "00000000-0000-4000-8000-000000000001", reply: "two"))
        try await runner.startTurn("one", idleTimeout: .milliseconds(50), launch: launch)
        await waitUntil { await !runner.isProcessRunning }
        try await runner.startTurn("two", idleTimeout: .seconds(60), launch: launch)
        await log.wait(for: 7)
        #expect(log.updates == [.turnStarted, .sessionIdentified("00000000-0000-4000-8000-000000000001"), .turnEnded(succeeded: true), .exited(nil), .turnStarted, .sessionIdentified("00000000-0000-4000-8000-000000000001"), .turnEnded(succeeded: true)])
        #expect(fake.launches().count == 2)
        await runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aPromptDuringAnIdleRetirementDoesNotWaitOutTheFullGrace() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        // A grace far longer than the bound below: only the prompt's expedite can end the retirement in time, however slow the machine.
        let runner = AgentRunner(agentID: Self.agent, hub: ConversationHub(), retirementGrace: .seconds(120), report: { _ in })
        // Ignores SIGTERM (before its result: the retirement's TERM can't come before the trap, #775), then finishes its
        // turn at once, so a retirement only ends at the SIGKILL.
        let script = #"trap '' TERM; echo '{"type":"result","subtype":"success","is_error":false,"result":"ok"}'; while :; do sleep 0.1; done"#
        let launch: AgentRunner.Launcher = {
            ProcessConfiguration(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], environment: ["PATH": "/usr/bin:/bin"], currentDirectory: temp.url)
        }
        try await runner.startTurn("one", idleTimeout: .milliseconds(50), launch: launch)
        await waitUntil { await !runner.isProcessRunning }
        let start = ContinuousClock.now
        try await runner.startTurn("two", idleTimeout: .seconds(60), launch: launch)
        #expect(ContinuousClock.now - start < .seconds(60))
        await runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func stopDuringALaunchLeavesNoProcess() async throws {
        let log = OrderedLog()
        let (temp, fake, runner, _) = try make(log)
        defer { temp.remove() }
        try fake.enqueue(["#await", FakeLine.initialize(sessionID: "00000000-0000-4000-8000-000000000001"), "#hang"])
        let slowLaunch: AgentRunner.Launcher = { [fake, temp] in
            try await Task.sleep(for: .milliseconds(300))
            return fake.configuration(workspace: temp.url)
        }
        let start = Task { try await runner.startTurn("go", idleTimeout: .seconds(60), launch: slowLaunch) }
        await waitUntil { await runner.isInTurn }
        await runner.stop()
        await #expect(throws: ProtocolError.self) { try await start.value }
        #expect(await !runner.isProcessRunning)
        #expect(await !runner.isInTurn)
        #expect(fake.launches().isEmpty)
        // A later prompt starts afresh.
        try await runner.startTurn("again", idleTimeout: .seconds(60), launch: { [fake, temp] in fake.configuration(workspace: temp.url) })
        #expect(await runner.isProcessRunning)
        await runner.stop()
        #expect(await !runner.isProcessRunning)
    }

    @Test(.timeLimit(.minutes(1)))
    func theIdleTimerFiringDuringATurnDoesNothing() async throws {
        let log = OrderedLog()
        let clock = ManualClock()
        let (temp, fake, runner, launch) = try make(log, idleClock: clock)
        defer { temp.remove() }
        // The second turn holds at `go` while the first turn's idle timeout passes on the manual clock (#1160: on real
        // time a loaded machine could let it pass before the second turn began, a legitimate retirement). Its
        // `.turnEnded` is the sentinel: had the timer retired the process mid-turn, the reply would never be reported.
        try fake.enqueue([
            "#await", FakeLine.initialize(sessionID: "00000000-0000-4000-8000-000000000001"), FakeLine.result("a"),
            "#await", "#touch second", "#waitfile go", FakeLine.result("b"),
        ])
        try await runner.startTurn("one", idleTimeout: .milliseconds(150), launch: launch)
        await waitUntil { await !runner.isInTurn }
        await clock.waitForSleepers()
        try await runner.startTurn("two", idleTimeout: .seconds(60), launch: launch)
        #expect(await fake.reached("second"))
        clock.advance(by: .seconds(1))
        #expect(await runner.isProcessRunning)
        try fake.touch("go")
        await log.wait(for: 5)
        #expect(log.updates == [.turnStarted, .sessionIdentified("00000000-0000-4000-8000-000000000001"), .turnEnded(succeeded: true), .turnStarted, .turnEnded(succeeded: true)])
        #expect(await runner.isProcessRunning)
        #expect(fake.launches().count == 1)
        await runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func theIdleTimeoutPassingBeforeTheNextTurnRetiresTheProcess() async throws {
        let log = OrderedLog()
        let clock = ManualClock()
        let (temp, fake, runner, launch) = try make(log, idleClock: clock)
        defer { temp.remove() }
        try fake.enqueue(FakeLine.textTurn(sessionID: "00000000-0000-4000-8000-000000000001", reply: "one"))
        try await runner.startTurn("one", idleTimeout: .milliseconds(150), launch: launch)
        await waitUntil { await !runner.isInTurn }
        await clock.waitForSleepers()
        clock.advance(by: .milliseconds(149))
        #expect(await runner.isProcessRunning)
        clock.advance(by: .milliseconds(1))
        await waitUntil { await !runner.isProcessRunning }
        await runner.stop()
    }
}

/// Holds the reporter on the first update matching `holding` until `release()`, so a test can act while the runner
/// waits for that update's delivery (a `startTurn` waits for its `.turnStarted` before writing the prompt).
final class ReportGate: Sendable {
    private struct State {
        var entered = false
        var released = false
        var waiter: CheckedContinuation<Void, Never>?
    }

    private let state = Mutex(State())
    private let holding: @Sendable (AgentRunnerUpdate) -> Bool

    init(holding: @escaping @Sendable (AgentRunnerUpdate) -> Bool) { self.holding = holding }

    /// Whether the reporter is (or was) held.
    var entered: Bool { state.withLock { $0.entered } }

    func pass(_ update: AgentRunnerUpdate) async {
        guard holding(update) else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let go = state.withLock { state -> Bool in
                state.entered = true
                if state.released { return true }
                state.waiter = continuation
                return false
            }
            if go { continuation.resume() }
        }
    }

    func release() {
        let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
            state.released = true
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume()
    }
}

@Suite(.timeLimit(.minutes(1))) struct AgentRunnerEdgeTests {
    static let agent = AgentRunnerTests.agent
    static let stamp = AgentRunnerTests.stamp
    static let sessionID = "00000000-0000-4000-8000-000000000001"

    /// The kernel handle of the pipe `fd` of `pid` is an end of (nil: not a pipe, or gone).
    static func pipeHandle(pid: pid_t, fd: Int32) -> UInt64? {
        var info = pipe_fdinfo()
        let size = Int32(MemoryLayout<pipe_fdinfo>.size)
        guard proc_pidfdinfo(pid, fd, PROC_PIDFDPIPEINFO, &info, size) == size else { return nil }
        return info.pipeinfo.pipe_handle
    }

    /// This process and its children that have an end of pipe `handle` open (as `pid:fd`).
    static func processesHoldingPipe(_ handle: UInt64) -> [String] {
        let me = getpid()
        var children = [pid_t](repeating: 0, count: 4096)
        let count = children.withUnsafeMutableBytes { proc_listchildpids(me, $0.baseAddress, Int32($0.count)) }
        var holders: [String] = []
        for pid in [me] + children.prefix(Int(max(count, 0))) where pid > 0 {
            let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard needed > 0 else { continue }
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / MemoryLayout<proc_fdinfo>.size + 32)
            let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * MemoryLayout<proc_fdinfo>.size))
            for fd in fds.prefix(Int(max(bytes, 0)) / MemoryLayout<proc_fdinfo>.size) where fd.proc_fdtype == PROX_FDTYPE_PIPE {
                if pipeHandle(pid: pid, fd: fd.proc_fd) == handle { holders.append("\(pid):\(fd.proc_fd)") }
            }
        }
        return holders
    }

    @Test(.timeLimit(.minutes(1)))
    func aPromptClaudeCannotReadKillsTheProcessAndReportsACrash() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fake = try FakeClaude.make(in: temp.url)
        let hub = ConversationHub()
        let log = OrderedLog()
        let gate = ReportGate { $0 == .turnStarted }
        let runner = AgentRunner(agentID: Self.agent, hub: hub, now: { Self.stamp }, report: { update in
            await gate.pass(update)
            await log.reporter(update)
        })
        // Claude closes its stdin but stays alive, so the prompt write fails with EPIPE. It waits for `probed` first, so
        // the test can read which pipe its stdin is.
        try fake.enqueue(["#waitfile probed", "#closestdin", FakeLine.initialize(sessionID: Self.sessionID), "#sleep 30"])
        let start = Task { try await runner.startTurn("hi", idleTimeout: .seconds(60), launch: { fake.configuration(workspace: temp.url) }) }
        #expect(await waitFor { !fake.launchPIDs().isEmpty })
        let stdin = try #require(fake.launchPIDs().first.flatMap { Self.pipeHandle(pid: $0, fd: 0) })
        #expect(!Self.processesHoldingPipe(stdin).isEmpty, "the fake's stdin, still open: the scan sees holders")
        try fake.touch("probed")
        // The init line is printed after the close. The write fails only once no read end is left: a child a parallel
        // test spawned while the runner held its copy (between the pipe and the spawn) keeps one until its exec (#710).
        #expect(await TerminalProbe.eventually { gate.entered && hub.conversation(Self.agent).info != nil })
        #expect(await waitFor { Self.processesHoldingPipe(stdin).isEmpty })
        gate.release()

        let error = await #expect(throws: ProtocolError.self) { try await start.value }
        #expect(error?.code == .launchFailed)
        #expect(error?.message.hasPrefix("Claude stopped accepting input") == true)
        // The runner killed the process; its exit ended the turn through the crash path.
        await log.wait(for: 3)
        #expect(log.updates == [
            .turnStarted, .sessionIdentified(Self.sessionID),
            .exited(AgentExit(reason: .crashed, message: "Claude was killed by signal \(SIGTERM)", at: Self.stamp)),
        ])
        #expect(hub.conversation(Self.agent).items.last == .processExit(ProcessExit(status: SIGTERM, signaled: true, message: nil)))
        #expect(await !runner.isProcessRunning)
        #expect(await !runner.isInTurn)
        #expect(fake.stdinLines().isEmpty)
        await runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func stopWhileTheTurnStartIsBeingReportedFailsThePromptWithoutWritingIt() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fake = try FakeClaude.make(in: temp.url)
        let hub = ConversationHub()
        let log = OrderedLog()
        let gate = ReportGate { $0 == .turnStarted }
        let runner = AgentRunner(agentID: Self.agent, hub: hub, now: { Self.stamp }, report: { update in
            await gate.pass(update)
            await log.reporter(update)
        })
        try fake.enqueue(["#await", FakeLine.initialize(sessionID: Self.sessionID), "#hang"])
        let start = Task { try await runner.startTurn("hi", idleTimeout: .seconds(60), launch: { fake.configuration(workspace: temp.url) }) }
        // The start is waiting for `.turnStarted` to be reported (the flush before the write).
        #expect(await TerminalProbe.eventually { gate.entered })
        let stop = Task { await runner.stop() }
        // The stop ends the process mid-flush; only then does the flush complete.
        #expect(await TerminalProbe.eventually { await !runner.isProcessRunning })
        gate.release()
        await stop.value

        let error = await #expect(throws: ProtocolError.self) { try await start.value }
        #expect(error == ProtocolError(code: .launchFailed, message: "Claude exited before the prompt was sent"))
        #expect(log.updates == [.turnStarted, .exited(nil)])
        #expect(fake.userLines().isEmpty)
        #expect(hub.conversation(Self.agent).items.last
            == .turnResult(TurnResult(isError: true, subtype: "stopped", text: "Stopped by Percolator", durationMs: nil, costUSD: nil, endedAt: Self.stamp)))
        #expect(await !runner.isInTurn)
    }

    @Test(.timeLimit(.minutes(1)))
    func stopDuringAnIdleRetirementWaitsForItAndReportsOneExit() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let log = OrderedLog()
        let runner = AgentRunner(agentID: Self.agent, hub: ConversationHub(), now: { Self.stamp }, report: log.reporter)
        let pidFile = temp.url.appending(path: "pid")
        // Ignores SIGTERM, so a retirement lasts until its SIGKILL (`ManagedProcess.terminate`'s grace). Answers only once
        // prompted: a result printed at spawn could be reported before `.turnStarted` under load (#610).
        let script = #"trap '' TERM; echo $$ > "$PID_FILE"; while read -r line; do case "$line" in *'"type":"user"'*) break ;; esac; done; echo '{"type":"result","subtype":"success","is_error":false,"result":"ok"}'; while :; do sleep 0.1; done"#
        let launch: AgentRunner.Launcher = {
            ProcessConfiguration(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], environment: ["PATH": "/usr/bin:/bin", "PID_FILE": pidFile.path], currentDirectory: temp.url)
        }
        try await runner.startTurn("one", idleTimeout: .milliseconds(50), launch: launch)
        // The retirement has begun once the runner has let go of the process.
        #expect(await TerminalProbe.eventually { await !runner.isProcessRunning })
        let pid = try #require(pid_t(String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(kill(pid, 0) == 0, "still retiring: SIGTERM is ignored")

        await runner.stop()
        #expect(kill(pid, 0) != 0 && errno == ESRCH, "stop returned only once the retirement had ended the process")
        #expect(log.updates == [.turnStarted, .turnEnded(succeeded: true), .exited(nil)])
    }
}

@Suite(.timeLimit(.minutes(1))) struct ConversationHubTests {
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

@Suite(.timeLimit(.minutes(1))) struct FakeClaudeTests {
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

@Suite(.timeLimit(.minutes(1))) struct DeliveryQueueTests {
    func drain(_ queue: DeliveryQueue) async -> [AgentRunnerUpdate] {
        queue.finish()
        var updates: [AgentRunnerUpdate] = []
        while let item = await queue.next() {
            if case let .update(update) = item { updates.append(update) }
        }
        return updates
    }

    @Test func identicalUndeliveredUpdatesCoalesce() async {
        let queue = DeliveryQueue()
        for _ in 0 ..< 1000 { queue.push(.waitingForUser) }
        #expect(queue.count == 1)
        #expect(await drain(queue) == [.waitingForUser])
    }

    @Test func aResumedCancelsTheUndeliveredWaitingBeforeIt() async {
        let queue = DeliveryQueue()
        queue.push(.turnStarted)
        for _ in 0 ..< 1000 {
            queue.push(.waitingForUser)
            queue.push(.resumed)
        }
        #expect(queue.count == 1)
        #expect(await drain(queue) == [.turnStarted])
    }

    @Test func differentUpdatesKeepTheirOrder() async {
        let queue = DeliveryQueue()
        let updates: [AgentRunnerUpdate] = [.turnStarted, .sessionIdentified("a"), .waitingForUser, .sessionIdentified("a"), .turnEnded(succeeded: true), .exited(nil)]
        for update in updates { queue.push(update) }
        #expect(await drain(queue) == updates)
    }

    @Test func aBarrierSeparatesOtherwiseIdenticalUpdates() async {
        let queue = DeliveryQueue()
        queue.push(.turnStarted)
        await withCheckedContinuation { (reached: CheckedContinuation<Void, Never>) in
            Task {
                // The consumer: takes the first update, then the barrier, then resumes the waiting pusher.
                _ = await queue.next()
                if case let .barrier(waiter)? = await queue.next() { waiter.resume() }
                reached.resume()
            }
            Task {
                await withCheckedContinuation { queue.pushBarrier($0) }
            }
        }
        queue.push(.turnStarted)
        #expect(queue.count == 1)
    }

    @Test func nextWaitsForAPushAndFinishEndsIt() async {
        let queue = DeliveryQueue()
        let waiting = Task { await queue.next() }
        try? await Task.sleep(for: .milliseconds(50))
        queue.push(.turnEnded(succeeded: true))
        guard case .update(.turnEnded(succeeded: true))? = await waiting.value else { Issue.record("expected the pushed update"); return }
        let ending = Task { await queue.next() }
        try? await Task.sleep(for: .milliseconds(50))
        queue.finish()
        #expect(await ending.value == nil)
    }
}
