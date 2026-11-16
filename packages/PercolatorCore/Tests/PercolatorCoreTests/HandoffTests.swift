import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

private func eventually(timeout: Duration = .seconds(30), _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    // A cancelled task (time limit) sleeps no more: stop instead of spinning to the deadline.
    while ContinuousClock.now < deadline, !Task.isCancelled {
        if await condition() { return true }
        do { try await Task.sleep(for: .milliseconds(20)) } catch { break }
    }
    return await condition()
}

struct Idle {
    let session: Session
    let agent: AgentID
    let claudeID: String
}

/// A root session whose agent has had one turn (so it has a Claude id) and whose transcript file exists, empty: what the TUI
/// would append to.
func idleAgent(_ f: ManagerFixture) async throws -> Idle {
    let session = try await f.rootSession()
    let agent = session.agents[0].id
    try f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))
    var events = f.hub.subscribe().makeAsyncIterator()
    try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "hello"))
    _ = await events.statuses(of: session.id, from: .idle, until: .idle)
    let claudeID = try #require(await f.store.session(session.id)?.agents[0].conversationID)
    let transcript = f.transcriptURL(for: claudeID)
    try FileManager.default.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: transcript)
    // The idle process goes away, as it would after its idle timeout: the next prompt launches (and resumes) a new one.
    await f.agents.stop([agent])
    return Idle(session: session, agent: agent, claudeID: claudeID)
}

func handOff(_ f: ManagerFixture, _ agent: AgentID, interrupt: Bool = false) async throws -> TerminalInfo {
    try await f.manager.openAgentInTerminal(OpenInTerminalParams(agentID: agent, interrupt: interrupt, cols: 100, rows: 30))
}

@Suite(.timeLimit(.minutes(1))) struct HandoffTests {
    @Test(.timeLimit(.minutes(1)))
    func openingAnIdleAgentStartsTheResumeCommandInATerminalTiedToTheAgent() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)

        let info = try await handOff(f, idle.agent)
        #expect(info.agentID == idle.agent)
        #expect(info.state == .running)
        // The resolved claude is the terminal's own process (no shell); `command` only shows it.
        #expect(info.command == "'\(f.fake.executable.path)' '--resume' '\(idle.claudeID)'")
        let argv = f.fake.directory.appending(path: "argv.log")
        #expect(await eventually {
            (try? String(contentsOf: argv, encoding: .utf8))?.hasSuffix("--- launch\n--resume\n\(idle.claudeID)\n") == true
        })

        let stored = try #require(await f.store.session(idle.session.id))
        #expect(stored.agents[0].mode == .terminal)
        #expect(stored.terminals.map(\.id) == [info.id])
        #expect(stored.status == .idle)
        #expect(await f.agents.isProcessRunning(idle.agent) == false)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRunningTurnIsRefusedWithoutInterruptAndStoppedWithIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        try f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.text("partial", messageID: "msg_9"), "#hang"])
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: idle.agent, text: "long task"))
        _ = await events.statuses(of: idle.session.id, from: .idle, until: .running)

        let refused = await #expect(throws: ProtocolError.self) { try await handOff(f, idle.agent) }
        #expect(refused?.code == .turnActive)
        #expect(try #require(await f.store.session(idle.session.id)).agents[0].mode == .rendered)

        let info = try await handOff(f, idle.agent, interrupt: true)
        let stored = try #require(await f.store.session(idle.session.id))
        #expect(stored.agents[0].mode == .terminal)
        #expect(stored.status == .idle)
        #expect(stored.terminals.map(\.id) == [info.id])
    }

    @Test(.timeLimit(.minutes(1)))
    func anAgentWithoutAConversationCantBeHandedOff() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let error = await #expect(throws: ProtocolError.self) { try await handOff(f, session.agents[0].id) }
        #expect(error?.code == .invalidRequest)
    }

    @Test(.timeLimit(.minutes(1)))
    func promptsAreRefusedWhileTheConversationIsInATerminal() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        _ = try await handOff(f, idle.agent)
        let error = await #expect(throws: ProtocolError.self) {
            try await f.manager.prompt(AgentPromptParams(agentID: idle.agent, text: "hi"))
        }
        #expect(error?.code == .inTerminal)
        let again = await #expect(throws: ProtocolError.self) { try await handOff(f, idle.agent) }
        #expect(again?.code == .invalidRequest)
    }

    @Test(.timeLimit(.minutes(1)))
    func whatTheTuiWritesToTheTranscriptReachesTheConversationUntilTheAgentReturns() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        _ = try await handOff(f, idle.agent)
        let before = await f.agents.conversation(of: idle.agent).items.count
        let lines = try String(contentsOf: ClaudeFixtures.url("transcript-interrupt-then-deny"), encoding: .utf8)
        let handle = try FileHandle(forWritingTo: f.transcriptURL(for: idle.claudeID))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(lines.utf8))
        try handle.close()
        #expect(await eventually { await f.agents.conversation(of: idle.agent).items.count > before })

        _ = try await f.manager.returnAgentToRendered(AgentTarget(agentID: idle.agent))
        let settled = await f.agents.conversation(of: idle.agent).items.count
        let more = try FileHandle(forWritingTo: f.transcriptURL(for: idle.claudeID))
        try more.seekToEnd()
        try more.write(contentsOf: Data(lines.utf8))
        try more.close()
        try await Task.sleep(for: .milliseconds(200))
        #expect(await f.agents.conversation(of: idle.agent).items.count == settled)
    }

    @Test(.timeLimit(.minutes(1)))
    func returningRemovesTheTerminalRestoresTheModeAndIsIdempotent() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        let info = try await handOff(f, idle.agent)

        let returned = try await f.manager.returnAgentToRendered(AgentTarget(agentID: idle.agent))
        #expect(returned.agents[0].mode == .rendered)
        #expect(returned.terminals.isEmpty)
        #expect(returned.agents[0].conversationID == idle.claudeID)
        #expect(await f.terminals.write(Data("x\n".utf8), to: info.id) == false)

        let again = try await f.manager.returnAgentToRendered(AgentTarget(agentID: idle.agent))
        #expect(again == returned)

        // The next prompt is an ordinary one again.
        try f.fake.enqueue(FakeLine.textTurn(reply: "Back"))
        try await f.manager.prompt(AgentPromptParams(agentID: idle.agent, text: "again"))
        await f.agents.stop([idle.agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func closingTheHandoffTerminalIsTheAgentReturning() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        let info = try await handOff(f, idle.agent)
        try await f.manager.closeTerminal(info.id)
        let stored = try #require(await f.store.session(idle.session.id))
        #expect(stored.agents[0].mode == .rendered)
        #expect(stored.terminals.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func whenTheTuiExitsByItselfTheAgentIsRenderedAgain() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        await f.terminals.setAgentTerminalExitHandler { [manager = f.manager] agent, terminal in
            await manager.handoffEnded(agent: agent, terminal: terminal)
        }
        let info = try await handOff(f, idle.agent)
        #expect(await eventually { await f.terminals.write(Data("exit 0\n".utf8), to: info.id) })

        #expect(await eventually {
            guard let stored = await f.store.session(idle.session.id) else { return false }
            return stored.agents[0].mode == .rendered && stored.terminals.isEmpty
        })
    }

    @Test(.timeLimit(.minutes(1)))
    func aTranscriptTheTuiStartedBecomesTheAgentsConversation() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        _ = try await handOff(f, idle.agent)
        // `/clear` inside the TUI starts a new transcript next to the old one.
        let newID = UUID().uuidString.lowercased()
        try "{}\n".write(to: f.transcriptURL(for: newID), atomically: true, encoding: .utf8)

        let returned = try await f.manager.returnAgentToRendered(AgentTarget(agentID: idle.agent))
        #expect(returned.agents[0].conversationID == newID)
        #expect(returned.agents[0].previousConversationIDs == [idle.claudeID])
        #expect(await f.agents.conversation(of: idle.agent).items.isEmpty) // rebuilt from the new, empty transcript
    }

    @Test(.timeLimit(.minutes(1)))
    func anAdoptedTranscriptSeedsWhatTheTuiRanWith() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        _ = try await handOff(f, idle.agent)
        let newID = UUID().uuidString.lowercased()
        try AgentSettingsManagerTests.transcriptLines().write(to: f.transcriptURL(for: newID))

        let returned = try await f.manager.returnAgentToRendered(AgentTarget(agentID: idle.agent))
        #expect(returned.agents[0].conversationID == newID)
        #expect(returned.agents[0].effective == AgentSettings(model: "claude-opus-5", effort: "high", permissionMode: "plan"))
        #expect(await f.agents.conversation(of: idle.agent).items.count == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func aTranscriptCreatedBeforeTheHandoffIsNeverAdopted() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        let info = try await handOff(f, idle.agent)
        // A conversation started by hand before the TUI, written to while it ran.
        let other = f.transcriptURL(for: UUID().uuidString.lowercased())
        try "{}\n".write(to: other, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.creationDate: info.createdAt.addingTimeInterval(-60)], ofItemAtPath: other.path)

        let returned = try await f.manager.returnAgentToRendered(AgentTarget(agentID: idle.agent))
        #expect(returned.agents[0].conversationID == idle.claudeID)
        #expect(returned.agents[0].previousConversationIDs.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func twoNewTranscriptsAreAmbiguousAndKeepTheCurrentConversation() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        _ = try await handOff(f, idle.agent)
        // A `/clear` in the TUI and a `claude` run by hand in the same folder: no telling which is the agent's.
        for _ in 0 ..< 2 { try "{}\n".write(to: f.transcriptURL(for: UUID().uuidString.lowercased()), atomically: true, encoding: .utf8) }

        let returned = try await f.manager.returnAgentToRendered(AgentTarget(agentID: idle.agent))
        #expect(returned.agents[0].conversationID == idle.claudeID)
        #expect(returned.agents[0].previousConversationIDs.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func resumeHandoffsRestartsTheMirrorOfALiveTerminalAndFinishesAnOrphan() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        _ = try await handOff(f, idle.agent)
        await f.agents.stopMirroring(idle.agent) // as after a daemon restart: the tail is gone, the terminal is back

        let before = await f.agents.conversation(of: idle.agent).items.count
        await f.manager.resumeHandoffs()
        let lines = try String(contentsOf: ClaudeFixtures.url("transcript-interrupt-then-deny"), encoding: .utf8)
        let handle = try FileHandle(forWritingTo: f.transcriptURL(for: idle.claudeID))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(lines.utf8))
        try handle.close()
        #expect(await eventually { await f.agents.conversation(of: idle.agent).items.count > before })

        // The terminal exits while the daemon is down: nothing to wait for any more.
        let terminal = try #require(await f.store.session(idle.session.id)?.terminals.first)
        try await f.store.updateSession(idle.session.id) { $0.terminals[0].state = .exited }
        await f.manager.resumeHandoffs()
        let stored = try #require(await f.store.session(idle.session.id))
        #expect(stored.agents[0].mode == .rendered)
        #expect(!stored.terminals.contains { $0.id == terminal.id })
    }

    // MARK: Races, failures and restarts

    @Test(.timeLimit(.minutes(1)))
    func aLateExitNoticeLeavesALiveHandoffAlone() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        let info = try await handOff(f, idle.agent)
        // The terminal is running (as after a restart that beat the notice), or the notice names one that is gone while the
        // agent's current hand-off lives on: neither ends the hand-off.
        await f.manager.handoffEnded(agent: idle.agent, terminal: info.id)
        await f.manager.handoffEnded(agent: idle.agent, terminal: TerminalID(host: ManagerFixture.host))
        let stored = try #require(await f.store.session(idle.session.id))
        #expect(stored.agents[0].mode == .terminal)
        #expect(stored.terminals.map(\.id) == [info.id])
        _ = try await f.manager.returnAgentToRendered(AgentTarget(agentID: idle.agent))
    }

    @Test(.timeLimit(.minutes(1)))
    func anExitNoticeWaitsForABusySessionInsteadOfBeingDropped() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        let info = try await handOff(f, idle.agent)
        #expect(await eventually { await f.terminals.write(Data("exit 0\n".utf8), to: info.id) })
        #expect(await eventually { await f.store.session(idle.session.id)?.terminals.first?.state == .exited })

        try await f.manager.beginOperation(on: idle.session.id)
        let ended = Task { await f.manager.handoffEnded(agent: idle.agent, terminal: info.id) }
        #expect(await eventually { await f.manager.operationWaiterCount(idle.session.id) == 1 })
        await f.manager.endOperation(on: idle.session.id)
        await ended.value
        let stored = try #require(await f.store.session(idle.session.id))
        #expect(stored.agents[0].mode == .rendered)
        #expect(stored.terminals.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aTuiThatCouldntStartEndsTheHandoffWithTheFailureShown() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        await f.manager.installTerminalHooks()
        let info = try await handOff(f, idle.agent)
        #expect(await eventually { await f.terminals.write(Data("exit 127\n".utf8), to: info.id) })
        #expect(await eventually {
            guard let stored = await f.store.session(idle.session.id) else { return false }
            return stored.agents[0].mode == .rendered && stored.terminals.isEmpty
        })
        let exit = try #require(await f.store.session(idle.session.id)?.agents[0].lastExit)
        #expect(exit.reason == .launchFailed)
        #expect(await f.store.session(idle.session.id)?.status == .stopped, "the session shows the failure like any other launch failure")
    }

    @Test(.timeLimit(.minutes(1)))
    func anExitNoticeAfterShutdownBeganLeavesTheHandoffTerminalOnDisk() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        let info = try await handOff(f, idle.agent)
        #expect(await eventually { await f.terminals.write(Data("exit 0\n".utf8), to: info.id) })
        #expect(await eventually { await f.store.session(idle.session.id)?.terminals.first?.state == .exited })

        await f.manager.beginShutdown()
        await f.manager.handoffEnded(agent: idle.agent, terminal: info.id)
        let stored = try #require(await f.store.session(idle.session.id))
        #expect(stored.agents[0].mode == .terminal, "a stopping daemon doesn't end hand-offs")
        #expect(stored.terminals.map(\.id) == [info.id])
    }

    @Test(.timeLimit(.minutes(1)))
    func closingAHandoffTerminalThatWaitedThroughShutdownIsRefusedAndLeavesItOnDisk() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        let info = try await handOff(f, idle.agent)

        try await f.manager.beginOperation(on: idle.session.id)
        let closing = Task { try await f.manager.closeTerminal(info.id) }
        #expect(await eventually { await f.manager.operationWaiterCount(idle.session.id) == 1 })
        await f.manager.beginShutdown()
        await f.manager.endOperation(on: idle.session.id)
        await #expect(throws: ProtocolError.self) { try await closing.value }
        let stored = try #require(await f.store.session(idle.session.id))
        #expect(stored.agents[0].mode == .terminal, "a stopping daemon doesn't end hand-offs")
        #expect(stored.terminals.map(\.id) == [info.id])
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppingTheTerminalsLeavesAHandoffTerminalRunningOnDisk() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        let info = try await handOff(f, idle.agent)
        await f.terminals.shutdown()
        let stored = try #require(await f.store.session(idle.session.id))
        #expect(stored.terminals.map(\.id) == [info.id])
        #expect(stored.terminals.first?.state == .running, "a clean stop leaves terminals running on disk")
        #expect(stored.agents[0].mode == .terminal)
    }

    @Test(.timeLimit(.minutes(1)))
    func archivingAfterTheTerminalsShutDownStillRemovesTheirEntries() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        _ = try await handOff(f, idle.agent)
        await f.manager.beginShutdown()
        await f.terminals.shutdown()
        let archived = try await f.manager.archiveSession(SessionArchiveParams(sessionID: idle.session.id, removeWorktree: false, force: false))
        #expect(archived.terminals.isEmpty, "restoreAll skips archived sessions, so nothing may stay behind")
        #expect(try #require(await f.store.session(idle.session.id)).terminals.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRealExitAfterShutdownBeganDoesNotEndTheHandoff() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        await f.manager.installTerminalHooks()
        let info = try await handOff(f, idle.agent)
        await f.manager.beginShutdown()
        #expect(await eventually { await f.terminals.write(Data("exit 0\n".utf8), to: info.id) })
        #expect(await eventually { await f.store.session(idle.session.id)?.terminals.first?.state == .exited })
        // The exit notice's task has had its chance to (wrongly) end the hand-off.
        try await Task.sleep(for: .milliseconds(300))
        let stored = try #require(await f.store.session(idle.session.id))
        #expect(stored.agents[0].mode == .terminal)
        #expect(stored.terminals.map(\.id) == [info.id])
    }

    @Test(.timeLimit(.minutes(1)))
    func closingAHandoffTerminalWhileShuttingDownFailsInsteadOfSucceedingSilently() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        let info = try await handOff(f, idle.agent)
        await f.manager.beginShutdown()
        await #expect(throws: ProtocolError.self) { try await f.manager.closeTerminal(info.id) }
        let stored = try #require(await f.store.session(idle.session.id))
        #expect(stored.agents[0].mode == .terminal)
        #expect(stored.terminals.map(\.id) == [info.id])
    }

    @Test(.timeLimit(.minutes(1)))
    func exit127NamesTheBinaryPathOnlyWhenClaudeDoesntResolve() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        await f.manager.installTerminalHooks()
        let info = try await handOff(f, idle.agent)
        // Claude is still there: the failure is about the directory or the environment.
        #expect(await eventually { await f.terminals.write(Data("exit 127\n".utf8), to: info.id) })
        #expect(await eventually { await f.store.session(idle.session.id)?.agents[0].mode == .rendered })
        let resolved = try #require(await f.store.session(idle.session.id)?.agents[0].lastExit)
        #expect(resolved.message?.contains("claude.binaryPath") == false)
        #expect(resolved.message?.contains("working directory") == true)

        // Claude has gone since: the path is the thing to check. (First, the earlier notice's work must be over.)
        await f.manager.waitForOperation(on: idle.session.id)
        await f.manager.endOperation(on: idle.session.id)
        let second = try await handOff(f, idle.agent)
        try FileManager.default.removeItem(at: f.fake.executable)
        // The executable is gone, so the terminal may already have failed with 127 by itself before this write: then the
        // write never lands and waiting for it would wait out the whole `eventually` (#420). Write until it lands or the
        // hand-off is over.
        #expect(await eventually {
            if await f.terminals.write(Data("exit 127\n".utf8), to: second.id) { return true }
            return await f.store.session(idle.session.id)?.agents[0].mode == .rendered
        })
        #expect(await eventually { await f.store.session(idle.session.id)?.agents[0].mode == .rendered })
        let missing = try #require(await f.store.session(idle.session.id)?.agents[0].lastExit)
        #expect(missing.message?.contains("claude.binaryPath") == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func closingAHandoffTerminalWaitsForABusySessionInsteadOfFailing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        let info = try await handOff(f, idle.agent)
        try await f.manager.beginOperation(on: idle.session.id)
        let closing = Task { try await f.manager.closeTerminal(info.id) }
        #expect(await eventually { await f.manager.operationWaiterCount(idle.session.id) == 1 })
        #expect(await f.store.session(idle.session.id)?.terminals.count == 1, "nothing happens while the operation runs")
        await f.manager.endOperation(on: idle.session.id)
        try await closing.value
        let stored = try #require(await f.store.session(idle.session.id))
        #expect(stored.agents[0].mode == .rendered)
        #expect(stored.terminals.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func restartingAnExitedHandoffTerminalRunsANewlyBuiltCommand() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        let info = try await handOff(f, idle.agent)
        let rebuilt = TerminalProgram(
            executable: f.fake.executable, arguments: ["--resume", "rebuilt"], strippedVariables: ClaudeProvider().strippedVariables
        )
        await f.terminals.setAgentCommandProvider { _, _, _ in rebuilt }
        #expect(await eventually { await f.terminals.write(Data("exit 0\n".utf8), to: info.id) })
        #expect(await eventually { await f.store.session(idle.session.id)?.terminals.first?.state == .exited })

        let restarted = try await f.manager.restartTerminal(TerminalRestartParams(terminalID: info.id, cols: 80, rows: 24))
        #expect(restarted.command == rebuilt.displayCommand)
        // #644: still the agent's work, so still utility.
        let root = try #require(await f.terminals.processesBySession()[idle.session.id]?.first)
        #expect(SchedulingPriority.of(root.pid) == SchedulingPriority.utility)
        #expect(try #require(await f.store.session(idle.session.id)).terminals.first?.command == rebuilt.displayCommand)
        _ = try await f.manager.returnAgentToRendered(AgentTarget(agentID: idle.agent))
    }

    @Test(.timeLimit(.minutes(1)))
    func archivingEndsTheHandoff() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        _ = try await handOff(f, idle.agent)
        let archived = try await f.manager.archiveSession(SessionArchiveParams(sessionID: idle.session.id, removeWorktree: false, force: false))
        #expect(archived.agents[0].mode == .rendered)
        #expect(archived.terminals.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRestoredHandoffRunsTheResumeCommandBuiltAgainAndIsMirrored() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        let info = try await handOff(f, idle.agent)
        // claude moved while the daemon was down.
        let moved = f.fake.directory.appending(path: "claude-moved")
        try FakeExecutable.install(FakeClaude.script, at: moved)
        try ManagerFixture.writeConfig(paths: f.paths, fake: f.fake, claudeHome: f.claudeHome, binaryPath: moved.path)

        let next = await restartDaemon(f)
        defer { Task { await next.terminals.shutdown() } }
        let stored = try #require(await f.store.session(idle.session.id))
        #expect(stored.agents[0].mode == .terminal)
        let terminal = try #require(stored.terminals.first)
        #expect(terminal.id == info.id && terminal.state == .running && terminal.restoredAt != nil)
        #expect(terminal.command?.contains(moved.path) == true)
        // #644: a restored hand-off is the agent's work too.
        let root = try #require(await next.terminals.processesBySession()[idle.session.id]?.first)
        #expect(SchedulingPriority.of(root.pid) == SchedulingPriority.utility)

        let before = await next.agents.conversation(of: idle.agent).items.count
        let lines = try String(contentsOf: ClaudeFixtures.url("transcript-interrupt-then-deny"), encoding: .utf8)
        let handle = try FileHandle(forWritingTo: f.transcriptURL(for: idle.claudeID))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(lines.utf8))
        try handle.close()
        #expect(await eventually { await next.agents.conversation(of: idle.agent).items.count > before })
        // Prompts stay refused: the conversation is the TUI's.
        let error = await #expect(throws: ProtocolError.self) {
            try await next.manager.prompt(AgentPromptParams(agentID: idle.agent, text: "hi"))
        }
        #expect(error?.code == .inTerminal)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRestoredHandoffWhoseClaudeIsGoneEndsWithTheFailureShown() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        _ = try await handOff(f, idle.agent)
        try ManagerFixture.writeConfig(
            paths: f.paths, fake: f.fake, claudeHome: f.claudeHome, binaryPath: f.temp.url.appending(path: "gone/claude").path
        )

        let next = await restartDaemon(f)
        defer { Task { await next.terminals.shutdown() } }
        let stored = try #require(await f.store.session(idle.session.id))
        #expect(stored.agents[0].mode == .rendered)
        #expect(stored.terminals.isEmpty)
        #expect(stored.agents[0].lastExit?.reason == .launchFailed)
        // The restore's own reason: claude can't be found.
        #expect(stored.agents[0].lastExit?.message?.contains("Can't find claude; set claude.binaryPath") == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func anAgentTerminalWhoseAgentIsRenderedIsNeverRelaunched() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        let info = try await handOff(f, idle.agent)
        // As if the daemon died halfway through a return: the agent is rendered, its terminal still listed as running.
        try await f.store.updateSession(idle.session.id) { $0.agents[0].mode = .rendered }

        let next = await restartDaemon(f)
        defer { Task { await next.terminals.shutdown() } }
        let terminal = try #require(await f.store.session(idle.session.id)?.terminals.first { $0.id == info.id })
        #expect(terminal.state == .exited)
        let refused = await #expect(throws: ProtocolError.self) {
            try await next.manager.restartTerminal(TerminalRestartParams(terminalID: info.id, cols: 80, rows: 24))
        }
        #expect(refused != nil)
        // It closes like any terminal.
        try await next.manager.closeTerminal(info.id)
        #expect(try #require(await f.store.session(idle.session.id)).terminals.isEmpty)
    }
}

struct Restarted {
    let agents: AgentSupervisor
    let terminals: TerminalSupervisor
    let manager: SessionManager
}

/// What a daemon restart over the fixture's home does: the old supervisors stop (terminals stay `running` on disk), new ones
/// start, hand-offs are prepared, terminals restored and hand-offs resumed, in `Daemon.start`'s order.
/// `environment` is the shell environment both new supervisors see.
func restartDaemon(_ f: ManagerFixture, environment: (@Sendable () async -> [String: String])? = nil) async -> Restarted {
    await f.terminals.shutdown()
    await f.agents.shutdown()
    let home = f.temp.url.path
    let environment: @Sendable () async -> [String: String] = environment ?? { ["PATH": "/usr/bin:/bin", "HOME": home] }
    let agents = AgentSupervisor(
        store: f.store, accounts: f.accounts, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
        environment: environment, now: { ManagerFixture.now }, transcriptPollInterval: .milliseconds(20)
    )
    let terminals = TerminalSupervisor(
        store: f.store, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
        environment: environment, shell: f.shell.executable, registry: f.registry, paths: f.paths, now: { ManagerFixture.now }
    )
    let manager = SessionManager(
        store: f.store, worktrees: WorktreeService(), configLoader: ConfigLoader(paths: f.paths), agents: agents,
        terminals: terminals, accounts: f.accounts, paths: f.paths, hostID: ManagerFixture.host, now: { ManagerFixture.now }
    )
    await manager.installTerminalHooks()
    await manager.prepareHandoffs()
    await terminals.restoreAll()
    await manager.resumeHandoffs()
    return Restarted(agents: agents, terminals: terminals, manager: manager)
}
