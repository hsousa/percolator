import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

private func watch(_ f: ManagerFixture, _ id: TerminalID) async throws -> TerminalProbe {
    let attachment = try await f.terminals.attach(id)
    let probe = TerminalProbe()
    probe.sink(attachment.replay)
    let subscriber = attachment.subscriber
    Task {
        await subscriber.drain { delivery in
            if case let .bytes(_, data) = delivery { probe.sink(data) }
        }
        probe.finish()
    }
    return probe
}

private func eventually(timeout: Duration = .seconds(30), _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        do { try await Task.sleep(for: .milliseconds(20)) } catch { break }
    }
    return await condition()
}

/// The fake Claude TUI (`FakeClaude` without `-p`).
private func tui(_ f: ManagerFixture) -> TerminalProgram {
    TerminalProgram(executable: f.fake.executable, arguments: ["--resume", "x"], strippedVariables: ClaudeProvider().strippedVariables)
}

@Suite(.timeLimit(.minutes(1))) struct TerminalHandoffTests {
    @Test(.timeLimit(.minutes(1)))
    func aHandoffTerminalRunsTheCommandWithAgentEnvAndIsTiedToTheAgent() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let json = #"""
        {"claude": {"binaryPath": "\#(f.fake.executable.path)"},
         "env": {"FAKE_CLAUDE_DIR": "\#(f.fake.directory.path)", "CLAUDE_CONFIG_DIR": "\#(f.claudeHome.path)"},
         "agent": {"env": {"AGENT_MARK": "yes"}}}
        """#
        try json.write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        let session = try await f.rootSession()
        let project = try #require(await f.store.project(session.projectID))
        let agent = session.agents[0].id

        let program = TerminalProgram(
            executable: f.fake.executable, arguments: ["--resume", "x"], strippedVariables: ClaudeProvider().strippedVariables
        )
        let info = try await f.terminals.openHandoff(agent: agent, program: program, cols: 90, rows: 30, session: session, project: project)
        #expect(info.agentID == agent)
        #expect(info.name == "Claude")
        #expect(info.command == "'\(f.fake.executable.path)' '--resume' 'x'")
        #expect(info.state == .running)
        #expect(try #require(await f.store.session(session.id)).terminals.first?.agentID == agent)

        let probe = try await watch(f, info.id)
        // The program itself is the terminal's process, not a shell running a command line.
        #expect(await probe.waitFor("TUI:--resume"))
        #expect(await probe.waitFor("TUI:x"))
        #expect(await f.terminals.write(Data("env AGENT_MARK\n".utf8), to: info.id))
        #expect(await probe.waitFor("yes"))
    }

    /// #644: an agent's terminal runs at utility QoS like its structured runs; the person's own shell at default, even
    /// opened from a utility thread (spawns otherwise inherit the spawning thread's QoS).
    @Test(.timeLimit(.minutes(1)))
    func aHandoffTerminalRunsAtUtilityAndAPlainShellAtDefault() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let expected = try await SchedulingPriority.expectedDefault()
        let session = try await f.rootSession()
        let project = try #require(await f.store.project(session.projectID))
        let agent = session.agents[0].id
        let (handoff, plain) = try await withThrowingTaskGroup { group in
            group.addTask(priority: .utility) {
                let handoff = try await f.terminals.openHandoff(agent: agent, program: tui(f), cols: 80, rows: 24, session: session, project: project)
                let plain = try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))
                return (handoff, plain)
            }
            return try #require(await group.next())
        }
        let roots = try #require(await f.terminals.processesBySession()[session.id])
        let handoffPID = try #require(roots.first { $0.source == .agent(agent) }?.pid)
        let plainPID = try #require(roots.first { $0.source == .terminal(plain.id) }?.pid)
        #expect(SchedulingPriority.of(handoffPID) == SchedulingPriority.utility)
        #expect(SchedulingPriority.of(plainPID) == expected)
        try await f.terminals.close(handoff.id)
        try await f.terminals.close(plain.id)
    }

    @Test(.timeLimit(.minutes(1)))
    func theExitHandlerRunsForAnAgentTerminalThatExitsButNotForAClose() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let project = try #require(await f.store.project(session.projectID))
        let agent = session.agents[0].id
        let seen = Mutex<[AgentID]>([])
        await f.terminals.setAgentTerminalExitHandler { agent, _ in seen.withLock { $0.append(agent) } }

        let exiting = try await f.terminals.openHandoff(agent: agent, program: tui(f), cols: 80, rows: 24, session: session, project: project)
        let probe = try await watch(f, exiting.id)
        #expect(await probe.waitFor("READY"))
        #expect(await f.terminals.write(Data("exit 3\n".utf8), to: exiting.id))
        #expect(await eventually { seen.withLock { $0 } == [agent] })

        let current = try #require(await f.store.session(session.id))
        let closing = try await f.terminals.openHandoff(agent: agent, program: tui(f), cols: 80, rows: 24, session: current, project: project)
        try await f.terminals.close(closing.id)
        try await Task.sleep(for: .milliseconds(200))
        #expect(seen.withLock { $0 } == [agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func aPlainTerminalDoesNotTriggerTheHandler() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let seen = Mutex(0)
        await f.terminals.setAgentTerminalExitHandler { _, _ in seen.withLock { $0 += 1 } }
        let info = try await f.manager.openTerminal(TerminalOpenParams(sessionID: session.id, preset: nil, cols: 80, rows: 24))
        let probe = try await watch(f, info.id)
        #expect(await probe.waitFor("READY"))
        #expect(await f.terminals.write(Data("exit 0\n".utf8), to: info.id))
        try await Task.sleep(for: .milliseconds(300))
        #expect(seen.withLock { $0 } == 0)
    }

    @Test func theResumeCommandNeedsAConversationAndExecsTheResolvedBinary() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let project = try #require(await f.store.project(session.projectID))
        let agentID = session.agents[0].id
        await #expect(throws: ProtocolError.self) {
            _ = try await f.agents.terminalCommand(for: session.agents[0], in: session, project: project)
        }

        let claudeID = "11111111-2222-3333-4444-555555555555"
        let updated = try await f.store.updateSession(session.id) { $0.agents[0].conversationID = claudeID }
        let agent = try #require(updated.agents.first { $0.id == agentID })
        let program = try await f.agents.terminalCommand(for: agent, in: updated, project: project)
        #expect(program == TerminalProgram(
            executable: f.fake.executable, arguments: ["--resume", claudeID], strippedVariables: ClaudeProvider().strippedVariables
        ))
    }
}
