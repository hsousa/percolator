import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorCore

/// A turn refused for its model (#814): the agent carries the model and the layer it came from, the host lists the model,
/// and a working turn, another model or a restart clears it.
@Suite(.timeLimit(.minutes(1))) struct ModelProblemTests {
    /// One turn Claude refuses for its model, as Claude Code 2.1.331 prints it (`model-not-found` fixture).
    private static let refusedTurn = [
        "#await", FakeLine.initialize(),
        #"{"type":"assistant","message":{"id":"m0","model":"<synthetic>","role":"assistant","content":[{"type":"text","text":"There's an issue with the selected model."}]},"parent_tool_use_id":null,"error":"model_not_found"}"#,
        #"{"type":"result","subtype":"success","is_error":true,"api_error_status":404,"api_error_type":"not_found_error","result":"There's an issue with the selected model.","duration_ms":5,"total_cost_usd":0}"#,
    ]

    private func runTurn(_ f: ManagerFixture, _ session: Session, lines: [String]) async throws {
        try f.fake.enqueue(lines)
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "go"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
    }

    /// Splices keys into the fixture's global config, which points agents at the fake `claude` (`ManagerFixture.writeConfig`).
    private func spliceConfig(_ f: ManagerFixture, _ replacement: String) throws {
        let text = try String(contentsOf: f.paths.configFile, encoding: .utf8)
        try text.replacingOccurrences(of: #""claude": {"#, with: replacement).write(to: f.paths.configFile, atomically: true, encoding: .utf8)
    }

    private func problem(_ f: ManagerFixture, _ session: Session) async -> AgentModelProblem? {
        await f.store.session(session.id)?.agents[0].modelProblem
    }

    @Test func theAgentsOwnPickIsNamedAndListedAndAnotherPickClearsIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        _ = try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: agent, settings: AgentSettings(model: "claude-old-1")))
        try await runTurn(f, session, lines: Self.refusedTurn)
        #expect(await problem(f, session) == AgentModelProblem(model: "claude-old-1", source: .agent))
        #expect(await f.store.unavailableModels[.claude] == ["claude-old-1"])
        #expect(await f.store.session(session.id)?.status == .idle)

        _ = try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: agent, settings: AgentSettings(model: "opus")))
        #expect(await TerminalProbe.eventually { await problem(f, session) == nil })
        await f.agents.stop([agent])
    }

    @Test func theProjectsUserDefaultIsNamedAsTheUserLayer() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        _ = try await f.setAgentDefault(session.projectID, .model, "claude-old-2")
        try await runTurn(f, session, lines: Self.refusedTurn)
        #expect(await problem(f, session) == AgentModelProblem(model: "claude-old-2", source: .projectUser))
        // Resetting that layer to Default leaves the agent on another model: the problem goes.
        _ = try await f.setAgentDefault(session.projectID, .model, nil)
        #expect(await TerminalProbe.eventually { await problem(f, session) == nil })
        await f.agents.stop([session.agents[0].id])
    }

    @Test func theSharedFileIsNamedAsTheSharedLayer() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try Data(#"{"version": 1, "agent": {"model": "claude-old-3"}}"#.utf8).write(to: f.repo.appending(path: ".percolator.json"))
        let session = try await f.rootSession()
        try await runTurn(f, session, lines: Self.refusedTurn)
        #expect(await problem(f, session) == AgentModelProblem(model: "claude-old-3", source: .projectShared))
        await f.agents.stop([session.agents[0].id])
    }

    @Test func theGlobalAgentModelIsNamedAsGlobal() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try spliceConfig(f, #""agent": {"model": "claude-old-4"}, "claude": {"#)
        let session = try await f.rootSession()
        try await runTurn(f, session, lines: Self.refusedTurn)
        #expect(await problem(f, session) == AgentModelProblem(model: "claude-old-4", source: .globalAgent))
        await f.agents.stop([session.agents[0].id])
    }

    @Test func theHostDefaultIsNamedAsTheHosts() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try spliceConfig(f, #""claude": {"model": "claude-old-5", "#)
        let session = try await f.rootSession()
        try await runTurn(f, session, lines: Self.refusedTurn)
        #expect(await problem(f, session) == AgentModelProblem(model: "claude-old-5", source: .host))

        // The fix writes the host default; a host default reaches no running agent but the refused ones.
        let handler = RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test,
            hostSettings: HostSettingsService(
                configFile: f.paths.configFile, loader: ConfigLoader(paths: f.paths), setPoolBudget: { _, _ in }, knownPools: { [] },
                probes: HostSettingsService.Probes(appleModelAvailable: { false }, userShimsInstalled: { false }), publish: { _ in }))
        let set = Request.hostSetSetting(HostSettingParams(key: HostSettingKey.agentDefault(.claude, .model), value: .string("opus")))
        #expect(await handler.handle(set) == .accepted)
        #expect(await problem(f, session) == nil)
        await f.agents.stop([session.agents[0].id])
    }

    @Test func configChangedSinceTheLaunchNamesTheModelThatRanAndNoLayer() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try spliceConfig(f, #""claude": {"model": "claude-old-6", "#)
        let session = try await f.rootSession()
        try f.fake.enqueue(["#await", FakeLine.initialize(), "#waitfile go", Self.refusedTurn[2], Self.refusedTurn[3]])
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "go"))
        #expect(await TerminalProbe.eventually { f.fake.launches().count == 1 })
        // Settings > Agents changes the default meanwhile: the running agent keeps the model it launched with.
        let text = try String(contentsOf: f.paths.configFile, encoding: .utf8)
        try text.replacingOccurrences(of: "claude-old-6", with: "claude-new-6").write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        try f.fake.touch("go")
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
        #expect(await problem(f, session) == AgentModelProblem(model: "claude-old-6", source: .unknown))
        #expect(await f.store.unavailableModels[.claude] == ["claude-old-6"])
        await f.agents.stop([session.agents[0].id])
    }

    @Test func aWorkingTurnUnlistsTheRefusedPickThoughItReportsAnotherID() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        _ = try await f.manager.setAgentSettings(SetAgentSettingsParams(agentID: agent, settings: AgentSettings(model: "opus")))
        try await runTurn(f, session, lines: Self.refusedTurn + ["#await", FakeLine.text("Hi"), FakeLine.result("Hi")])
        #expect(await f.store.unavailableModels[.claude] == ["opus"])
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "again"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
        // FakeClaude reports `claude-test`, not `opus`.
        #expect(await f.store.unavailableModels[.claude] == nil)
        #expect(await problem(f, session) == nil)
        await f.agents.stop([agent])
    }

    @Test func nothingSetIsTheCLIDefaultNamedByWhatTheAgentRanAndAWorkingTurnClearsBoth() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        // One launch answers both prompts: the fake keeps running once a turn ends.
        try await runTurn(f, session, lines: Self.refusedTurn + ["#await", FakeLine.text("Hi"), FakeLine.result("Hi")])
        // FakeClaude's init says it runs `claude-test`.
        #expect(await problem(f, session) == AgentModelProblem(model: "claude-test", source: .cliDefault))
        #expect(await f.store.unavailableModels[.claude] == ["claude-test"])

        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "again"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
        #expect(await problem(f, session) == nil)
        #expect(await f.store.unavailableModels[.claude] == nil)
        await f.agents.stop([session.agents[0].id])
    }

    @Test func anotherErrorLeavesNoProblem() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await runTurn(f, session, lines: ["#await", FakeLine.initialize(), FakeLine.limitResult(text: "Overloaded", status: 529)])
        #expect(await problem(f, session) == nil)
        #expect(await f.store.unavailableModels.isEmpty)
        await f.agents.stop([session.agents[0].id])
    }

    @Test func aRestartClearsTheProblem() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await runTurn(f, session, lines: Self.refusedTurn)
        #expect(await problem(f, session) != nil)
        await f.agents.stop([session.agents[0].id])
        await f.agents.restoreRunningTasks()
        #expect(await problem(f, session) == nil)
    }
}
