import Foundation
import PercolatorProtocol
@testable import PercolatorCore
import Testing

/// The runner's side of the seam a provider like Codex needs: awaited handshake steps, notifications, per-step timeouts,
/// answered prompts, per-turn settings and the provider's name in what the runner says. Driven through `StubConnection`
/// over `FakeClaude`.
@Suite(.timeLimit(.minutes(1))) struct AgentRunnerSeamTests {
    typealias Fixture = AgentRunnerStubConnectionTests.Fixture
    static let sessionID = AgentRunnerStubConnectionTests.sessionID
    static let promptLine = AgentRunnerStubConnectionTests.promptLine

    static func success(_ id: String) -> String {
        #"{"type":"control_response","response":{"subtype":"success","request_id":"\#(id)","response":{}}}"#
    }

    static func failure(_ id: String, _ message: String) -> String {
        #"{"type":"control_response","response":{"subtype":"error","request_id":"\#(id)","error":"\#(message)"}}"#
    }

    static func isExit(_ update: AgentRunnerUpdate) -> Bool {
        if case .exited = update { true } else { false }
    }

    // MARK: Handshake steps

    @Test(.timeLimit(.minutes(1)))
    func anAwaitedStepIsAnsweredBeforeTheNextStepAndTheTurnStart() async throws {
        let f = try Fixture(steps: [.request(.threadStart, awaited: true, timeout: nil), .notify, .request(.getSettings, awaited: false, timeout: nil)])
        defer { f.temp.remove() }
        try f.fake.enqueue([
            // The awaited request's answer comes late: nothing after it may be written, nor the turn started, before it.
            "#control-silent", "#sleep 0.3", Self.success("percolator-ctl-1"),
            "#control-silent",
            "#control " + FakeLine.settingsResponse(model: "m", effort: nil),
            "#await", FakeLine.initialize(sessionID: Self.sessionID), FakeLine.result("ok"),
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        let seen = await updates.collect { $0.endsTurn }
        #expect(f.fake.stdinLines() == [
            StubConnection.handshakeLine(.threadStart, id: "percolator-ctl-1"),
            StubConnection.notifyLine,
            StubConnection.handshakeLine(.getSettings, id: "percolator-ctl-2"),
            Self.promptLine,
        ])
        // The answer's thread id and settings are reported ahead of the turn.
        let identified = try #require(seen.firstIndex(of: .sessionIdentified(StubConnection.threadID)))
        let started = try #require(seen.firstIndex(of: .turnStarted))
        #expect(identified < started)
        #expect(try #require(seen.firstIndex(of: .effective(AgentSettings(model: "stub-model")))) < started)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedAwaitedStepFailsTheLaunchBeforeThePromptIsPublished() async throws {
        let f = try Fixture(steps: [.request(.threadStart, awaited: true, timeout: nil), .notify])
        defer { f.temp.remove() }
        try f.fake.enqueue(["#control-error no thread", "#hang"])
        var updates = f.log.stream.makeAsyncIterator()
        let error = await #expect(throws: ProtocolError.self) { try await f.start("hi") }
        #expect(error == ProtocolError(code: .launchFailed, message: "Couldn't start Stub: no thread"))
        let seen = await updates.collect(until: Self.isExit)
        #expect(seen.count == 1)
        guard case .exited(let exit?) = seen.last else { Issue.record("no launch failure: \(seen)"); return }
        #expect(exit.reason == .launchFailed)
        #expect(exit.message == "Couldn't start Stub: no thread")
        #expect(f.hub.conversation(AgentRunnerTests.agent).items.isEmpty)
        #expect(f.fake.stdinLines() == [StubConnection.handshakeLine(.threadStart, id: "percolator-ctl-1")])
        #expect(f.calls.turns.isEmpty)
        #expect(await !f.runner.isProcessRunning)
        #expect(await !f.runner.isBusy)
    }

    @Test(.timeLimit(.minutes(1)))
    func anAwaitedStepTimesOutOnItsOwnTimeout() async throws {
        // The channel default is pushed far past the time limit, so only the step's own timeout can end the wait.
        let f = try Fixture(steps: [.request(.threadStart, awaited: true, timeout: .milliseconds(200))], controlTimeout: .seconds(600))
        defer { f.temp.remove() }
        try f.fake.enqueue(["#control-silent", "#hang"])
        var updates = f.log.stream.makeAsyncIterator()
        let clock = ContinuousClock()
        let started = clock.now
        let error = await #expect(throws: ProtocolError.self) { try await f.start("hi") }
        // 200 ms step + spawn + terminate grace (3 s) + drain (2 s), with room for load; ignoring the step timeout would hang to the time limit.
        #expect(clock.now - started < .seconds(30))
        #expect(error == ProtocolError(code: .launchFailed, message: "Couldn't start Stub: timeout"))
        #expect(await updates.collect(until: Self.isExit).count == 1)
        #expect(f.hub.conversation(AgentRunnerTests.agent).items.isEmpty)
        #expect(await !f.runner.isProcessRunning)
    }

    @Test(.timeLimit(.minutes(1)))
    func aThreadReadyWithAnInvalidIDIdentifiesNothing() async throws {
        let f = try Fixture(steps: [.request(.threadStart, awaited: true, timeout: nil)], threadID: "../not-a-thread")
        defer { f.temp.remove() }
        try f.fake.enqueue(["#control {}", "#await", FakeLine.result("ok"), "#hang"])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        let seen = await updates.collect { $0.endsTurn }
        // The settings it reported still count; the id never reaches the owner (it would go into argv and paths).
        #expect(seen.contains(.effective(AgentSettings(model: "stub-model"))))
        #expect(!seen.contains { if case .sessionIdentified = $0 { true } else { false } })
        await f.runner.stop()
    }

    // MARK: Fallback

    static let fallback: [StubStep] = [.fallback(.threadResume, otherwise: .threadStart, timeout: nil)]
    static let resumeLine = StubConnection.handshakeLine(.threadResume, id: "percolator-ctl-1")
    static let startLine = StubConnection.handshakeLine(.threadStart, id: "percolator-ctl-2")

    @Test(.timeLimit(.minutes(1)))
    func anAnsweredFirstStepSendsNoFallback() async throws {
        let f = try Fixture(steps: Self.fallback)
        defer { f.temp.remove() }
        try f.fake.enqueue(["#control {}", "#await", FakeLine.initialize(sessionID: Self.sessionID), FakeLine.result("ok"), "#hang"])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        let seen = await updates.collect { $0.endsTurn }
        #expect(seen.contains(.sessionIdentified(StubConnection.threadID)))
        #expect(f.fake.stdinLines() == [Self.resumeLine, Self.promptLine])
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedFirstStepSendsTheFallbackBeforeTheTurn() async throws {
        let f = try Fixture(steps: Self.fallback)
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#control-error no rollout", "#control {}", "#await", FakeLine.initialize(sessionID: Self.sessionID), FakeLine.result("ok"), "#hang",
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        let seen = await updates.collect { $0.endsTurn }
        let identified = try #require(seen.firstIndex(of: .sessionIdentified(StubConnection.threadID)))
        #expect(identified < (try #require(seen.firstIndex(of: .turnStarted))))
        #expect(f.fake.stdinLines() == [Self.resumeLine, Self.startLine, Self.promptLine])
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailureThatIsNotARefusalSendsNoFallback() async throws {
        // An error answer the connection doesn't mark as the provider's refusal fails the launch like any other failure.
        let f = try Fixture(steps: Self.fallback, marksRefusals: false)
        defer { f.temp.remove() }
        try f.fake.enqueue(["#control-error no rollout", "#hang"])
        var updates = f.log.stream.makeAsyncIterator()
        let error = await #expect(throws: ProtocolError.self) { try await f.start("hi") }
        #expect(error == ProtocolError(code: .launchFailed, message: "Couldn't start Stub: no rollout"))
        _ = await updates.collect(until: Self.isExit)
        #expect(f.fake.stdinLines() == [Self.resumeLine])
        #expect(f.hub.conversation(Self.agent).items.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aConflictRefusalFailsTheLaunchWithoutTheFallback() async throws {
        // Another process holds what the first step asked for: the fallback would fork it, so the launch fails instead.
        let f = try Fixture(steps: Self.fallback)
        defer { f.temp.remove() }
        try f.fake.enqueue(["#control-error conflict: held elsewhere", "#hang"])
        var updates = f.log.stream.makeAsyncIterator()
        let error = await #expect(throws: ProtocolError.self) { try await f.start("hi") }
        #expect(error == ProtocolError(code: .launchFailed, message: "Couldn't start Stub: conflict: held elsewhere"))
        guard case .exited(let exit?) = await updates.collect(until: Self.isExit).last else { Issue.record("no launch failure"); return }
        #expect(exit.reason == .launchFailed)
        #expect(!f.fake.stdinLines().contains(Self.startLine))
        #expect(!f.fake.stdinLines().contains(Self.promptLine))
        #expect(await !f.runner.isProcessRunning)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFirstStepThatTimesOutFailsTheLaunchWithoutTheFallback() async throws {
        let f = try Fixture(steps: [.fallback(.threadResume, otherwise: .threadStart, timeout: .milliseconds(200))])
        defer { f.temp.remove() }
        try f.fake.enqueue(["#control-silent", "#hang"])
        var updates = f.log.stream.makeAsyncIterator()
        let error = await #expect(throws: ProtocolError.self) { try await f.start("hi") }
        #expect(error == ProtocolError(code: .launchFailed, message: "Couldn't start Stub: timeout"))
        guard case .exited(let exit?) = await updates.collect(until: Self.isExit).last else { Issue.record("no launch failure"); return }
        #expect(exit.reason == .launchFailed)
        // (Under load the fake may not have logged the first step before it was stopped.)
        #expect(!f.fake.stdinLines().contains(Self.startLine))
        #expect(await !f.runner.isProcessRunning)
    }

    @Test(.timeLimit(.minutes(1)))
    func anExitDuringTheFirstStepFailsTheLaunchWithoutTheFallback() async throws {
        let f = try Fixture(steps: Self.fallback)
        defer { f.temp.remove() }
        try f.fake.enqueue(["#control-silent", "#stderr gone", "#exit 3"])
        var updates = f.log.stream.makeAsyncIterator()
        let error = await #expect(throws: ProtocolError.self) { try await f.start("hi") }
        #expect(error == ProtocolError(code: .launchFailed, message: "Couldn't start Stub: Stub exited with status 3: gone"))
        guard case .exited(let exit?) = await updates.collect(until: Self.isExit).last else { Issue.record("no launch failure"); return }
        #expect(exit.reason == .launchFailed)
        #expect(f.fake.stdinLines() == [Self.resumeLine])
        #expect(await !f.runner.isProcessRunning)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedFallbackFailsTheLaunch() async throws {
        let f = try Fixture(steps: Self.fallback)
        defer { f.temp.remove() }
        try f.fake.enqueue(["#control-error no rollout", "#control-error no cwd", "#hang"])
        var updates = f.log.stream.makeAsyncIterator()
        let error = await #expect(throws: ProtocolError.self) { try await f.start("hi") }
        #expect(error == ProtocolError(code: .launchFailed, message: "Couldn't start Stub: no cwd"))
        _ = await updates.collect(until: Self.isExit)
        #expect(f.fake.stdinLines() == [Self.resumeLine, Self.startLine])
        #expect(f.hub.conversation(Self.agent).items.isEmpty)
        #expect(await !f.runner.isProcessRunning)
    }

    // MARK: Before the prompt

    static let agent = AgentRunnerTests.agent

    @Test(.timeLimit(.minutes(1)))
    func aStopWhileAnAwaitedStepIsPendingEndsNoTurn() async throws {
        let f = try Fixture(steps: [.request(.threadStart, awaited: true, timeout: nil)])
        defer { f.temp.remove() }
        try f.fake.enqueue(["#control-silent", "#hang"])
        var updates = f.log.stream.makeAsyncIterator()
        let start = Task { try await f.start("hi") }
        _ = try await f.fake.waitForStdin(count: 1)
        await f.runner.stop()
        let error = await #expect(throws: ProtocolError.self) { try await start.value }
        #expect(error?.code == .launchFailed)
        // The prompt was never published, so there is no turn to say "stopped" about, nor to record.
        #expect(await updates.collect(until: Self.isExit) == [.exited(nil)])
        #expect(f.hub.conversation(Self.agent).items.isEmpty)
        #expect(f.turnLog.read(Self.agent).isEmpty)
        #expect(f.fake.stdinLines() == [StubConnection.handshakeLine(.threadStart, id: "percolator-ctl-1")])
        #expect(await !f.runner.isBusy)
    }

    @Test(.timeLimit(.minutes(1)))
    func aCrashWhileAnAwaitedStepIsPendingFailsTheLaunch() async throws {
        let f = try Fixture(steps: [.request(.threadStart, awaited: true, timeout: nil)])
        defer { f.temp.remove() }
        try f.fake.enqueue(["#control-silent", "#stderr no thread for you", "#exit 3"])
        var updates = f.log.stream.makeAsyncIterator()
        let message = "Couldn't start Stub: Stub exited with status 3: no thread for you"
        let error = await #expect(throws: ProtocolError.self) { try await f.start("hi") }
        #expect(error == ProtocolError(code: .launchFailed, message: message))
        let seen = await updates.collect(until: Self.isExit)
        #expect(seen.count == 1)
        guard case .exited(let exit?) = seen.last else { Issue.record("no launch failure: \(seen)"); return }
        #expect(exit.reason == .launchFailed)
        #expect(exit.message == message)
        #expect(f.hub.conversation(Self.agent).items.isEmpty)
        #expect(f.turnLog.read(Self.agent).isEmpty)
        #expect(await !f.runner.isProcessRunning)
        #expect(await !f.runner.isBusy)
    }

    @Test(.timeLimit(.minutes(1)))
    func anInterruptWhileAnAwaitedStepIsPendingFailsTheStartAndSendsNothing() async throws {
        let f = try Fixture(steps: [.request(.threadStart, awaited: true, timeout: nil)])
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#control-silent", "#waitfile go", Self.success("percolator-ctl-1"),
            "#await", FakeLine.result("again"), "#hang",
        ])
        var updates = f.log.stream.makeAsyncIterator()
        let start = Task { try await f.start("hi") }
        _ = try await f.fake.waitForStdin(count: 1)
        await f.runner.interrupt()
        try f.fake.touch("go")
        let error = await #expect(throws: ProtocolError.self) { try await start.value }
        #expect(error == ProtocolError(code: .launchFailed, message: "Interrupted before Stub got the prompt"))
        #expect(f.hub.conversation(Self.agent).items.isEmpty)
        #expect(f.calls.turns.isEmpty)
        // The process started fine and stays for the next prompt, which nothing interrupts.
        #expect(await f.runner.isProcessRunning)
        #expect(await !f.runner.isBusy)
        try await f.start("again")
        let seen = await updates.collect { $0.endsTurn }.filter { !$0.isStatus }
        #expect(seen == [.sessionIdentified(StubConnection.threadID), .turnStarted, .turnEnded(succeeded: true)])
        #expect(f.fake.stdinLines() == [
            StubConnection.handshakeLine(.threadStart, id: "percolator-ctl-1"),
            #"{"message":{"content":"again","role":"user"},"type":"user"}"#,
        ])
        #expect(f.fake.launches().count == 1)
        await f.runner.stop()
    }

    // MARK: Prompts

    @Test(.timeLimit(.minutes(1)))
    func aRefusedPromptEndsItsTurnAndKeepsTheProcess() async throws {
        let f = try Fixture(answersPrompts: true)
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", Self.success("percolator-ctl-1"), FakeLine.initialize(sessionID: Self.sessionID), FakeLine.result("ok"),
            "#await", Self.failure("percolator-ctl-2", "bad model"), "#hang",
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        // An accepted prompt's turn ends with its own result.
        #expect(await updates.collect { $0.endsTurn }.filter { !$0.isStatus } == [.turnStarted, .sessionIdentified(Self.sessionID), .turnEnded(succeeded: true)])
        try await f.start("again")
        #expect(await updates.collect { $0.endsTurn }.filter { !$0.isStatus } == [.turnStarted, .turnEnded(succeeded: false)])
        #expect(f.calls.turns.map(\.requestID) == ["percolator-ctl-1", "percolator-ctl-2"])
        #expect(f.hub.conversation(AgentRunnerTests.agent).items.contains {
            if case .turnResult(let result) = $0 { result.isError && result.text == "bad model" } else { false }
        })
        #expect(await f.runner.isProcessRunning)
        #expect(await !f.runner.isBusy)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aPromptNobodyAnswersGetsAFreshIDOutsideTheChannel() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(FakeLine.textTurn(sessionID: Self.sessionID, reply: "ok"))
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        _ = await updates.collect { $0.endsTurn }
        let id = try #require(f.calls.turns.first?.requestID)
        #expect(id.hasPrefix("percolator-") && !id.hasPrefix("percolator-ctl-"))
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aPromptAnswerTimeoutLeavesItsTurnRunning() async throws {
        let f = try Fixture(answersPrompts: true, controlTimeout: .milliseconds(200))
        defer { f.temp.remove() }
        // The prompt's answer never comes; the turn's own result comes well after the answer timed out.
        try f.fake.enqueue(["#await", "#sleep 0.6", FakeLine.initialize(sessionID: Self.sessionID), FakeLine.result("ok"), "#hang"])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        #expect(await updates.collect { $0.endsTurn }.filter { !$0.isStatus } == [.turnStarted, .sessionIdentified(Self.sessionID), .turnEnded(succeeded: true)])
        let results = f.hub.conversation(Self.agent).items.filter { if case .turnResult = $0 { true } else { false } }
        #expect(results.count == 1)
        #expect(await f.runner.isProcessRunning)
        await f.runner.stop()
        // Nothing else ended the turn meanwhile.
        #expect(!(await updates.collect(until: Self.isExit)).contains { $0.endsTurn })
    }

    @Test(.timeLimit(.minutes(1)))
    func aPromptRefusedAfterItsTurnEndedLeavesTheNextTurnAlone() async throws {
        let f = try Fixture(answersPrompts: true)
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.sessionID), FakeLine.result("ok"),
            // The first prompt's refusal arrives while the second turn runs.
            "#await", Self.failure("percolator-ctl-1", "late"), "#sleep 0.3", Self.success("percolator-ctl-2"), FakeLine.result("again"), "#hang",
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        _ = await updates.collect { $0.endsTurn }
        try await f.start("again")
        #expect(await updates.collect { $0.endsTurn }.filter { !$0.isStatus } == [.turnStarted, .turnEnded(succeeded: true)])
        #expect(!f.hub.conversation(Self.agent).items.contains {
            if case .turnResult(let result) = $0 { result.text == "late" } else { false }
        })
        await f.runner.stop()
    }

    // MARK: Per-turn settings

    @Test(.timeLimit(.minutes(1)))
    func aPerTurnPickKeepsTheProcessAndRidesOnTheNextPrompt() async throws {
        let f = try Fixture(liveSettings: false, settingsPerTurn: true)
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await", FakeLine.initialize(sessionID: Self.sessionID), FakeLine.result("ok"),
            "#await", FakeLine.result("again"), "#hang",
        ])
        let first = AgentSettings(model: "first")
        var updates = f.log.stream.makeAsyncIterator()
        try await f.runner.startTurn("hi", idleTimeout: .seconds(60), launchWithSettings: { [fake = f.fake, url = f.temp.url] in
            LaunchPlan(configuration: fake.configuration(workspace: url), settings: first, conversation: .new(id: nil))
        })
        _ = await updates.collect { $0.endsTurn }

        let picked = AgentSettings(model: "second")
        #expect(await f.runner.reconcile(to: picked) == AgentRunner.Reconciled(running: true, previous: first, applied: true))
        try await f.start("again")
        let seen = await updates.collect { $0.endsTurn }
        #expect(seen.contains(.effective(picked)))
        #expect(!seen.contains(where: Self.isExit))
        #expect(f.calls.turns.map(\.settings) == [first, picked])
        #expect(f.fake.launches().count == 1)
        #expect(!f.calls.all.contains { $0.hasPrefix("setting") })
        #expect(await f.runner.isProcessRunning)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aClearedPerTurnFieldRetiresTheProcess() async throws {
        let f = try Fixture(liveSettings: false, settingsPerTurn: true)
        defer { f.temp.remove() }
        try f.fake.enqueue(["#await", FakeLine.initialize(sessionID: Self.sessionID), FakeLine.result("ok"), "#hang"])
        try f.fake.enqueue(FakeLine.textTurn(sessionID: Self.sessionID, reply: "again"))
        let first = AgentSettings(model: "first", effort: "high")
        var updates = f.log.stream.makeAsyncIterator()
        try await f.runner.startTurn("hi", idleTimeout: .seconds(60), launchWithSettings: { [fake = f.fake, url = f.temp.url] in
            LaunchPlan(configuration: fake.configuration(workspace: url), settings: first, conversation: .new(id: nil))
        })
        _ = await updates.collect { $0.endsTurn }

        // A prompt can't say "the provider's default effort", so the idle process is retired and the relaunch goes without it.
        let picked = AgentSettings(model: "first")
        #expect(await f.runner.reconcile(to: picked) == AgentRunner.Reconciled(running: true, previous: first, applied: true))
        _ = await updates.collect { $0 == .exited(nil) }
        #expect(await !f.runner.isProcessRunning)
        try await f.runner.startTurn("again", idleTimeout: .seconds(60), launchWithSettings: { [fake = f.fake, url = f.temp.url] in
            LaunchPlan(configuration: fake.configuration(workspace: url), settings: picked, conversation: .new(id: nil))
        })
        _ = await updates.collect { $0.endsTurn }
        #expect(f.fake.launches().count == 2)
        #expect(f.calls.turns.map(\.settings) == [first, picked])
        await f.runner.stop()
    }

    // MARK: Wording

    @Test(.timeLimit(.minutes(1)))
    func aCrashNamesTheProvider() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(["#await", "#exit 3"])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("hi")
        let seen = await updates.collect(until: Self.isExit)
        guard case .exited(let exit?) = seen.last else { Issue.record("no crash: \(seen)"); return }
        #expect(exit.message == "Stub exited with status 3")
    }
}
