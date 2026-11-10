import Foundation
import PercolatorProtocol
@testable import PercolatorCore
import Synchronization
import Testing

/// Holds a launch's `release` (which the reader awaits between the process's exit and `ended()`) until opened.
final class ReleaseGate: Sendable {
    private struct State {
        var entered = 0
        var open = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    var entered: Int { state.withLock { $0.entered } }
    var isOpen: Bool { state.withLock { $0.open } }

    func hold() async {
        await withCheckedContinuation { continuation in
            let passes = state.withLock { state in
                state.entered += 1
                if state.open { return true }
                state.waiters.append(continuation)
                return false
            }
            if passes { continuation.resume() }
        }
    }

    func open() {
        let waiters = state.withLock { state in
            state.open = true
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume() }
    }
}

/// A prompt landing after a provider process exited on its own (idle) but before the runner handled that exit (#401).
@Suite(.timeLimit(.minutes(1))) struct AgentRunnerExitRaceTests {
    static let sessionID = "00000000-0000-4000-8000-000000000001"

    struct Fixture {
        let temp: TempDir
        let fake: FakeClaude
        let hub = ConversationHub()
        let log = UpdateLog()
        let gate = ReleaseGate()
        let runner: AgentRunner

        init() throws {
            temp = try TempDir()
            fake = try FakeClaude.make(in: temp.url)
            let log = log
            let gate = gate
            // A runner that doesn't wait reaches the second `.turnStarted` with the exited process still held: opening the
            // gate there lets the exit be handled mid-start, as in the real race, instead of hanging the test.
            let reporter = log.reporter
            let starts = Mutex(0)
            runner = AgentRunner(agentID: AgentRunnerTests.agent, hub: hub, now: { AgentRunnerTests.stamp }, report: { update in
                if update == .turnStarted, starts.withLock({ $0 += 1; return $0 }) == 2 { gate.open() }
                await reporter(update)
            })
        }

        /// Every launch's release waits on the gate (opened by the second turn's start at the latest).
        func start(_ text: String) async throws {
            let gate = gate
            try await runner.startTurn(text, idleTimeout: .seconds(60), launchWithSettings: { [fake, temp] in
                LaunchPlan(
                    configuration: fake.configuration(workspace: temp.url), settings: AgentSettings(), conversation: .new(id: nil),
                    release: { await gate.hold() })
            })
        }
    }

    /// Runs the first turn, whose process then ends with `exit` while idle, and returns once its reader holds in `release`.
    private func firstTurnThenIdleExit(_ f: Fixture, exit: String, updates: inout AsyncStream<AgentRunnerUpdate>.Iterator) async throws {
        try f.fake.enqueue(FakeLine.textTurn(sessionID: Self.sessionID, reply: "one") + [exit])
        try f.fake.enqueue(FakeLine.textTurn(sessionID: Self.sessionID, reply: "two"))
        try await f.start("first")
        #expect(await updates.collect { $0.endsTurn }.last == .turnEnded(succeeded: true))
        #expect(await waitFor { f.gate.entered == 1 })
        #expect(await f.runner.holdsProcess)
    }

    @Test(.timeLimit(.minutes(1)))
    func aPromptRacingAnIdleCrashRelaunchesAndRunsTheTurn() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        var updates = f.log.stream.makeAsyncIterator()
        try await firstTurnThenIdleExit(f, exit: "#exit 3", updates: &updates)

        let second = Task { try await f.start("second") }
        #expect(await waitFor { await f.runner.endedProcessWaiterCount == 1 || f.gate.isOpen })
        f.gate.open()
        try await second.value

        // The crash is reported as one (not as this prompt's failed launch), then the prompt runs on a fresh process.
        let seen = await updates.collect { $0.endsTurn }
        #expect(seen.first == .exited(AgentExit(reason: .crashed, message: "Claude exited with status 3", at: AgentRunnerTests.stamp)))
        #expect(seen.contains(.turnStarted))
        #expect(seen.last == .turnEnded(succeeded: true))
        #expect(f.fake.launches().count == 2)
        #expect(f.gate.entered == 1)
        let items = f.hub.conversation(AgentRunnerTests.agent).items
        let exitIndex = items.firstIndex { if case .processExit = $0 { true } else { false } }
        let promptIndex = items.firstIndex { if case let .user(prompt) = $0 { prompt.text == "second" } else { false } }
        #expect(exitIndex != nil && promptIndex != nil && exitIndex! < promptIndex!)
        #expect(items.count(where: { if case let .user(prompt) = $0 { prompt.text == "second" } else { false } }) == 1)
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aPromptRacingACleanIdleExitRelaunchesWithoutACrashRow() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        var updates = f.log.stream.makeAsyncIterator()
        try await firstTurnThenIdleExit(f, exit: "#exit 0", updates: &updates)

        let second = Task { try await f.start("second") }
        #expect(await waitFor { await f.runner.endedProcessWaiterCount == 1 || f.gate.isOpen })
        f.gate.open()
        try await second.value

        let seen = await updates.collect { $0.endsTurn }
        #expect(seen.first == .exited(nil))
        #expect(seen.last == .turnEnded(succeeded: true))
        #expect(f.fake.launches().count == 2)
        #expect(!f.hub.conversation(AgentRunnerTests.agent).items.contains { if case .processExit = $0 { true } else { false } })
        await f.runner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aStopWhileThePromptWaitsFailsItWithoutRelaunching() async throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        var updates = f.log.stream.makeAsyncIterator()
        try await firstTurnThenIdleExit(f, exit: "#exit 3", updates: &updates)

        let second = Task { try await f.start("second") }
        #expect(await waitFor { await f.runner.endedProcessWaiterCount == 1 || f.gate.isOpen })
        #expect(await f.runner.endedProcessWaiterCount == 1)
        let stop = Task { await f.runner.stop() }
        #expect(await waitFor { await f.runner.stopCount == 1 })
        f.gate.open()
        await stop.value

        await #expect(throws: ProtocolError(code: .launchFailed, message: "The agent was stopped while Claude was starting")) {
            try await second.value
        }
        #expect(f.fake.launches().count == 1)
        #expect(await !f.runner.isInTurn)
        #expect(await !f.runner.holdsProcess)
        #expect(!f.hub.conversation(AgentRunnerTests.agent).items.contains { if case let .user(prompt) = $0 { prompt.text == "second" } else { false } })
    }
}
