import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Holds what a launch hook starts, for the test to await once the prompt is in.
private actor Started<Value: Sendable> {
    private(set) var tasks: [Task<Value, any Error>] = []
    func add(_ task: Task<Value, any Error>) { tasks.append(task) }
}

/// Picks and project defaults that race a prompt's launch or each other: each is applied once it can be, and whatever
/// is stored last is what Claude runs with.
@Suite struct AgentSettingsRaceTests {
    static func changeRequests(_ fake: FakeClaude) -> [String] { AgentSettingsManagerTests.changeRequests(fake) }

    /// Answers for two changes (`set_model`, then `get_settings`, twice).
    static let twoChanges = [
        "#control {}", "#control " + FakeLine.settingsResponse(model: "claude-x", effort: nil),
        "#control {}", "#control " + FakeLine.settingsResponse(model: "claude-y", effort: nil),
    ]

    /// Prompts the session's agent and waits for the turn to end.
    static func prompt(_ f: ManagerFixture, _ session: Session) async throws {
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "hello"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
    }

    @Test(.timeLimit(.minutes(1)))
    func aPickWhileAPromptLaunchesWaitsAndThenReachesClaude() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let id = session.agents[0].id
        try f.fake.enqueue(FakeLine.textTurn(reply: "Hi") + Self.twoChanges)
        let started = Started<Agent>()
        let manager = f.manager
        await f.agents.setBeforeLaunchForTesting {
            await started.add(Task { try await manager.setAgentSettings(SetAgentSettingsParams(agentID: id, settings: AgentSettings(model: "opus"))) })
            _ = await TerminalProbe.eventually(timeout: .seconds(5)) { await manager.operationWaiterCount(session.id) == 1 }
        }
        try await Self.prompt(f, session)
        let pick = try #require(await started.tasks.first)
        let agent = try await pick.value
        #expect(agent.settings == AgentSettings(model: "opus"))
        // Launched before the pick was stored, so Claude hears it live.
        #expect(f.fake.launches().first?.contains("--model=opus") == false)
        #expect(Self.changeRequests(f.fake) == ["set_model opus", "get_settings"])
        await f.agents.stop([id])
    }

    @Test(.timeLimit(.minutes(1)))
    func twoQuickPicksBothSucceedAndTheLastStoredIsWhatClaudeRuns() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let id = session.agents[0].id
        try f.fake.enqueue(FakeLine.textTurn(reply: "Hi") + Self.twoChanges)
        let started = Started<Agent>()
        let manager = f.manager
        await f.agents.setBeforeLaunchForTesting {
            for model in ["opus", "sonnet"] {
                await started.add(Task { try await manager.setAgentSettings(SetAgentSettingsParams(agentID: id, settings: AgentSettings(model: model))) })
            }
            _ = await TerminalProbe.eventually(timeout: .seconds(5)) { await manager.operationWaiterCount(session.id) == 2 }
        }
        try await Self.prompt(f, session)
        for task in await started.tasks { _ = try await task.value }
        let stored = try #require(await f.store.session(session.id)?.agents[0].settings?.model)
        #expect(Self.changeRequests(f.fake).last { $0.hasPrefix("set_model") } == "set_model \(stored)")
        await f.agents.stop([id])
    }

    @Test(.timeLimit(.minutes(1)))
    func aDefaultChangeRacingALaunchStillReachesClaude() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let id = session.agents[0].id
        try f.fake.enqueue(FakeLine.textTurn(reply: "Hi") + Self.twoChanges)
        let started = Started<Project>()
        let manager = f.manager
        let store = f.store
        await f.agents.setBeforeLaunchForTesting {
            let params = SetProjectAgentDefaultsParams(projectID: session.projectID, settings: AgentSettings(model: "sonnet"))
            await started.add(Task { try await manager.setProjectAgentDefaults(params) })
            _ = await TerminalProbe.eventually { await store.project(session.projectID)?.agentDefaults?.model == "sonnet" }
        }
        try await Self.prompt(f, session)
        _ = try await #require(await started.tasks.first).value
        let launchedWithIt = f.fake.launches().first?.contains("--model=sonnet") == true
        #expect(launchedWithIt || Self.changeRequests(f.fake) == ["set_model sonnet", "get_settings"], "\(f.fake.launches()) \(f.fake.stdinLines())")
        await f.agents.stop([id])
    }

    @Test(.timeLimit(.minutes(1)))
    func aPickAndADefaultChangeTogetherLeaveThePickInForce() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let id = session.agents[0].id
        try await AgentSettingsManagerTests.runTurn(f, session: session, extra: Self.twoChanges)
        async let pick = f.manager.setAgentSettings(SetAgentSettingsParams(agentID: id, settings: AgentSettings(model: "opus")))
        async let defaults = f.manager.setProjectAgentDefaults(SetProjectAgentDefaultsParams(projectID: session.projectID, settings: AgentSettings(model: "sonnet")))
        _ = try await (pick, defaults)
        #expect(Self.changeRequests(f.fake).last { $0.hasPrefix("set_model") } == "set_model opus")
        await f.agents.stop([id])
    }

    @Test(.timeLimit(.minutes(1)))
    func twoConcurrentDefaultChangesLeaveTheLastStoredInForce() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let id = session.agents[0].id
        try await AgentSettingsManagerTests.runTurn(f, session: session, extra: Self.twoChanges)
        async let first = f.manager.setProjectAgentDefaults(SetProjectAgentDefaultsParams(projectID: session.projectID, settings: AgentSettings(model: "sonnet")))
        async let second = f.manager.setProjectAgentDefaults(SetProjectAgentDefaultsParams(projectID: session.projectID, settings: AgentSettings(model: "haiku")))
        _ = try await (first, second)
        let stored = try #require(await f.store.project(session.projectID)?.agentDefaults?.model)
        #expect(Self.changeRequests(f.fake).last { $0.hasPrefix("set_model") } == "set_model \(stored)")
        await f.agents.stop([id])
    }

    // MARK: Effective after a cleared field

    @Test(.timeLimit(.minutes(1)))
    func aFieldClearedWithNothingRunningLeavesEffective() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let id = session.agents[0].id
        let both = try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: id, settings: AgentSettings(model: "opus", effort: "high")))
        #expect(both.effective == AgentSettings(model: "opus", effort: "high"))
        let modelOnly = try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: id, settings: AgentSettings(model: "opus")))
        #expect(modelOnly.effective == AgentSettings(model: "opus"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aFieldClearedWhileRunningLeavesEffectiveAndKeepsWhatClaudeReported() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let id = session.agents[0].id
        _ = try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: id, settings: AgentSettings(effort: "high")))
        try await AgentSettingsManagerTests.runTurn(f, session: session)
        // What Claude would report it runs with.
        await f.agents.recordForTesting(.effective(AgentSettings(effort: "high")), agent: id, session: session.id)
        let before = try #require(await f.store.session(session.id)?.agents[0].effective)
        #expect(before.effort == "high")

        let agent = try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: id, settings: AgentSettings()))
        #expect(agent.effective == AgentSettings(model: before.model, permissionMode: before.permissionMode))
        #expect(await TerminalProbe.eventually { await !f.agents.isProcessRunning(id) })
        await f.agents.stop([id])
    }

    // MARK: Reported values without a runner (after a restart)

    @Test(.timeLimit(.minutes(1)))
    func withNoRunnerAPickKeepsWhatClaudeReportedForTheOtherFields() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let id = session.agents[0].id
        // What a daemon restart finds: Claude's last report, and no runner.
        try await f.store.updateSession(session.id) { $0.agents[0].effective = AgentSettings(model: "claude-sonnet-5-5", permissionMode: "default") }
        let agent = try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: id, settings: AgentSettings(effort: "high")))
        #expect(await f.agents.runnerCount == 0)
        #expect(agent.effective == AgentSettings(model: "claude-sonnet-5-5", effort: "high", permissionMode: "default"))
    }

    @Test(.timeLimit(.minutes(1)))
    func withAStoppedRunnerAPickKeepsWhatClaudeReportedForTheOtherFields() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let id = session.agents[0].id
        try await AgentSettingsManagerTests.runTurn(f, session: session)
        await f.agents.stop([id])
        #expect(await f.agents.runnerCount == 1)
        try await f.store.updateSession(session.id) { $0.agents[0].effective = AgentSettings(model: "claude-sonnet-5-5", permissionMode: "default") }
        let agent = try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: id, settings: AgentSettings(effort: "high")))
        #expect(agent.effective == AgentSettings(model: "claude-sonnet-5-5", effort: "high", permissionMode: "default"))
    }

    @Test(.timeLimit(.minutes(1)))
    func withNoRunnerClearingTheModelDropsOnlyTheModel() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let id = session.agents[0].id
        try await f.store.updateSession(session.id) {
            $0.agents[0].settings = AgentSettings(model: "opus")
            $0.agents[0].effective = AgentSettings(model: "claude-opus-5", effort: "high", permissionMode: "default")
        }
        let agent = try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: id, settings: AgentSettings()))
        #expect(agent.effective == AgentSettings(effort: "high", permissionMode: "default"))
    }

    @Test(.timeLimit(.minutes(1)))
    func withNoRunnerADefaultChangeKeepsWhatClaudeReportedForTheOtherFields() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await f.store.updateSession(session.id) { $0.agents[0].effective = AgentSettings(model: "claude-sonnet-5-5", permissionMode: "default") }
        _ = try await f.manager.setProjectAgentDefaults(SetProjectAgentDefaultsParams(projectID: session.projectID, settings: AgentSettings(effort: "low")))
        #expect(await f.store.session(session.id)?.agents[0].effective == AgentSettings(model: "claude-sonnet-5-5", effort: "low", permissionMode: "default"))
    }

    // MARK: The target is read once a launch settles

    @Test(.timeLimit(.minutes(1)))
    func aReconcileParkedOnALaunchSendsWhatIsStoredWhenItWakesNotWhatWasStoredBefore() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let id = session.agents[0].id
        try f.fake.enqueue(FakeLine.textTurn(reply: "Hi") + Self.twoChanges)
        let reconciles = Reconciles()
        let agents = f.agents
        let store = f.store
        await f.agents.setBeforeLaunchForTesting {
            // Stored after the launch read its flags: `a` parks on the launch, then `b` replaces it before it wakes.
            _ = try? await store.updateSession(session.id) { $0.agents[0].settings = AgentSettings(model: "a") }
            await reconciles.add(await agents.scheduleReconcile(agent: id, session: session.id))
            _ = await TerminalProbe.eventually { await agents.startSettledWaiterCount(id) == 1 }
            _ = try? await store.updateSession(session.id) { $0.agents[0].settings = AgentSettings(model: "b") }
            await reconciles.add(await agents.scheduleReconcile(agent: id, session: session.id))
        }
        try await Self.prompt(f, session)
        for task in await reconciles.tasks { await task.value }
        let requests = Self.changeRequests(f.fake)
        #expect(!requests.contains("set_model a"))
        #expect(requests == ["set_model b", "get_settings"])
        await f.agents.stop([id])
    }

    // MARK: Context window

    @Test(.timeLimit(.minutes(1)))
    func aWindowWaitingForUsageDiesWithTheProcess() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let id = session.agents[0].id
        await f.agents.recordForTesting(.contextWindow(1000, model: nil), agent: id, session: session.id)
        await f.agents.recordForTesting(.exited(nil), agent: id, session: session.id)
        await f.agents.recordForTesting(.contextUsage(42), agent: id, session: session.id)
        #expect(await f.store.session(session.id)?.agents[0].context == ContextUsage(usedTokens: 42))
    }
}

private actor Reconciles {
    private(set) var tasks: [Task<Void, Never>] = []
    func add(_ task: Task<Void, Never>) { tasks.append(task) }
}
