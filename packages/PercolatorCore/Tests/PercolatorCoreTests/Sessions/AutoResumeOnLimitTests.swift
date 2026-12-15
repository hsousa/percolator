import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `agent.autoResumeOnLimit` (#912): when a stored usage limit with a known reset time passes (timer, or startup past it),
/// the daemon queues one "continue" prompt for the agent, like any queued prompt.
@Suite(.timeLimit(.minutes(1))) struct AutoResumeOnLimitTests {
    private static let resetEpoch = Int(ManagerFixture.now.timeIntervalSince1970) + 3600
    private static let reset = Date(timeIntervalSince1970: TimeInterval(resetEpoch))
    /// From the limit turn to past its reset and the resume grace (#1399).
    private static let pastExpiry: Duration = .seconds(3600) + AgentSupervisor.limitResumeGrace

    private struct Rig {
        let f: ManagerFixture
        let clock: ManualClock
        let session: Session
        var agent: AgentID { session.agents[0].id }
    }

    private func rig(enabled: Bool?) async throws -> Rig {
        let clock = ManualClock()
        let f = try await ManagerFixture.make(agentClock: clock)
        if let enabled {
            let json = #"""
            {"claude": {"binaryPath": "\#(f.fake.executable.path)"}, "agent": {"autoResumeOnLimit": \#(enabled)},
             "env": {"FAKE_CLAUDE_DIR": "\#(f.fake.directory.path)", "CLAUDE_CONFIG_DIR": "\#(f.claudeHome.path)"}}
            """#
            try json.write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        }
        return Rig(f: f, clock: clock, session: try await f.rootSession())
    }

    private static let limitTurn = [
        "#await", FakeLine.initialize(),
        FakeLine.rateLimit(status: "rejected", type: "five_hour", resetsAt: resetEpoch),
        FakeLine.limitResult(text: "You've hit your limit", status: 429),
    ]

    private static func prompts(_ fake: FakeClaude) -> [String] {
        fake.userLines().compactMap { line in
            guard let data = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let message = object["message"] as? [String: Any] else { return nil }
            return message["content"] as? String
        }
    }

    private func limited(_ rig: Rig) async throws {
        try rig.f.fake.enqueue(Self.limitTurn + FakeLine.textTurn(reply: "Back"))
        try await rig.f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "go"))
        await turnRecorded(rig)
        await rig.clock.waitForSleepers(1)
    }

    /// The limit turn's end is in the store, so both of its limit reports have armed the reset timer (#970). Neither the
    /// stored limit nor `isInTurn` says that: both can hold before the second report is recorded.
    private func turnRecorded(_ rig: Rig) async {
        #expect(await waitFor { await rig.f.store.session(rig.session.id)?.unread == true })
        #expect(await rig.f.store.session(rig.session.id)?.agents[0].limit != nil)
        #expect(await waitFor { await !rig.f.agents.isInTurn(rig.agent) })
    }

    /// #970: the limit turn reports two limits and each re-arms the reset timer, so a clock advanced between them leaves
    /// the second timer's deadline out of reach.
    @Test func theClockIsNotAdvancedBeforeTheSecondLimitReportRearmsTheTimer() async throws {
        let rig = try await rig(enabled: true)
        defer { rig.f.temp.remove() }
        let gate = Gate()
        defer { gate.open() }
        let reports = Mutex(0)
        await rig.f.agents.setBeforeRecordForTesting { update in
            guard case .limitReached = update, reports.withLock({ $0 += 1; return $0 }) == 2 else { return }
            await gate.wait()
        }
        let returned = Mutex(false)
        let waiting = Task {
            try await limited(rig)
            returned.withLock { $0 = true }
        }
        defer { waiting.cancel() }
        #expect(await waitFor { gate.entered == 1 })
        #expect(await staysFalse(for: .milliseconds(200)) { returned.withLock { $0 } })
        gate.open()
        try await waiting.value
    }

    @Test func theSettingIsOffByDefault() throws {
        #expect(try !ResolvedConfig(JSONDecoder().decode(PercolatorConfig.self, from: Data("{}".utf8))).autoResumeOnLimit)
        #expect(try ResolvedConfig(JSONDecoder().decode(PercolatorConfig.self, from: Data(#"{"agent":{"autoResumeOnLimit":true}}"#.utf8))).autoResumeOnLimit)
    }

    @Test func aLimitResumesTheAgentOnceAtItsReset() async throws {
        let rig = try await rig(enabled: true)
        defer { rig.f.temp.remove() }
        try await limited(rig)
        rig.clock.advance(by: .seconds(3599))
        #expect(Self.prompts(rig.f.fake) == ["go"], "not before the reset")
        rig.clock.advance(by: .seconds(1))
        // #1399: the limit stays stored through the grace (clients stop showing it at the reset), then clears and resumes.
        rig.clock.advance(by: AgentSupervisor.limitResumeGrace - .seconds(1))
        #expect(await staysFalse(for: .milliseconds(100)) { Self.prompts(rig.f.fake).count > 1 }, "not within the grace")
        #expect(await rig.f.store.session(rig.session.id)?.agents[0].limit != nil)
        rig.clock.advance(by: .seconds(1))
        #expect(await TerminalProbe.eventually { Self.prompts(rig.f.fake).count == 2 })
        #expect(Self.prompts(rig.f.fake) == ["go", SessionManager.limitResumePrompt])
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isInTurn(rig.agent) })
        #expect(await rig.f.store.session(rig.session.id)?.agents[0].limit == nil)
        #expect(Self.prompts(rig.f.fake).count == 2, "once per limit")
    }

    @Test(arguments: [false, true]) func withoutTheSettingNothingResumes(explicit: Bool) async throws {
        let rig = try await rig(enabled: explicit ? false : nil)
        defer { rig.f.temp.remove() }
        try await limited(rig)
        rig.clock.advance(by: Self.pastExpiry)
        #expect(await TerminalProbe.eventually { await rig.f.store.session(rig.session.id)?.agents[0].limit == nil })
        #expect(Self.prompts(rig.f.fake) == ["go"])
    }

    @Test func aLimitWithoutAResetTimeStaysManual() async throws {
        let rig = try await rig(enabled: true)
        defer { rig.f.temp.remove() }
        await rig.f.agents.recordForTesting(.limitReached(AgentLimit(kind: .other)), agent: rig.agent, session: rig.session.id)
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .seconds(5 * 3600))
        #expect(await TerminalProbe.eventually { await rig.f.store.session(rig.session.id)?.agents[0].limit == nil })
        #expect(Self.prompts(rig.f.fake).isEmpty)
    }

    @Test func aTurnThatEndedWithoutALimitHasNothingToResume() async throws {
        let rig = try await rig(enabled: true)
        defer { rig.f.temp.remove() }
        try rig.f.fake.enqueue(FakeLine.textTurn(reply: "hi"))
        try await rig.f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "go"))
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isInTurn(rig.agent) && Self.prompts(rig.f.fake).count == 1 })
        #expect(await rig.f.agents.limitTimerCount == 0)
        rig.clock.advance(by: .seconds(6 * 3600))
        #expect(Self.prompts(rig.f.fake) == ["go"])
    }

    @Test func aPromptTheAgentHasQueuedGoesFirstAndNothingExtraIsSent() async throws {
        let rig = try await rig(enabled: true)
        defer { rig.f.temp.remove() }
        try rig.f.fake.enqueue(Self.limitTurn)
        try await rig.f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "go"))
        await turnRecorded(rig)
        let stored = try #require(await rig.f.store.session(rig.session.id))
        try await rig.f.agents.enqueuePrompt("second", agent: rig.agent, in: stored)
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: Self.pastExpiry)
        #expect(await TerminalProbe.eventually { await rig.f.store.session(rig.session.id)?.agents[0].limit == nil })
        #expect(!Self.prompts(rig.f.fake).contains(SessionManager.limitResumePrompt))
    }

    @Test func anArchivedSessionIsNotResumed() async throws {
        let rig = try await rig(enabled: true)
        defer { rig.f.temp.remove() }
        try await limited(rig)
        try await rig.f.store.updateSession(rig.session.id) { $0.status = .archived }
        rig.clock.advance(by: Self.pastExpiry)
        #expect(await staysFalse(for: .milliseconds(200)) { Self.prompts(rig.f.fake).count > 1 })
        #expect(Self.prompts(rig.f.fake) == ["go"])
    }

    @Test func aDrainingDaemonDoesNotResume() async throws {
        let rig = try await rig(enabled: true)
        defer { rig.f.temp.remove() }
        try await limited(rig)
        await rig.f.manager.setDraining(true)
        rig.clock.advance(by: Self.pastExpiry)
        #expect(await TerminalProbe.eventually { await rig.f.store.session(rig.session.id)?.agents[0].limit == nil })
        #expect(Self.prompts(rig.f.fake) == ["go"])
    }

    @Test func aNewerLimitIsLeftToItsOwnTimer() async throws {
        let rig = try await rig(enabled: true)
        defer { rig.f.temp.remove() }
        try await limited(rig)
        let later = AgentLimit(kind: .weekly, resetsAt: Self.reset.addingTimeInterval(86_400))
        await rig.f.agents.recordForTesting(.limitReached(later), agent: rig.agent, session: rig.session.id)
        rig.clock.advance(by: Self.pastExpiry)
        #expect(await rig.f.store.session(rig.session.id)?.agents[0].limit == later)
        #expect(Self.prompts(rig.f.fake) == ["go"])
    }

    @Test func aRestartPastTheResetResumesOnceAndAnotherRestartDoesNot() async throws {
        let rig = try await rig(enabled: true)
        defer { rig.f.temp.remove() }
        let past = AgentLimit(kind: .session, resetsAt: ManagerFixture.now.addingTimeInterval(-60))
        try await rig.f.store.updateSession(rig.session.id) { $0.agents[0].limit = past }
        try rig.f.fake.enqueue(FakeLine.textTurn(reply: "Back"))
        await rig.f.agents.restoreLimits()
        #expect(await TerminalProbe.eventually { Self.prompts(rig.f.fake) == [SessionManager.limitResumePrompt] })
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isInTurn(rig.agent) })
        #expect(await rig.f.store.session(rig.session.id)?.agents[0].limit == nil)
        await rig.f.agents.restoreLimits()
        #expect(await staysFalse(for: .milliseconds(200)) { Self.prompts(rig.f.fake).count > 1 })
    }

    /// #1399: a restart within the grace keeps the limit and resumes at the grace's end.
    @Test func aRestartWithinTheGraceResumesAtItsEnd() async throws {
        let rig = try await rig(enabled: true)
        defer { rig.f.temp.remove() }
        let past = AgentLimit(kind: .session, resetsAt: ManagerFixture.now.addingTimeInterval(-20))
        try await rig.f.store.updateSession(rig.session.id) { $0.agents[0].limit = past }
        try rig.f.fake.enqueue(FakeLine.textTurn(reply: "Back"))
        await rig.f.agents.restoreLimits()
        #expect(await rig.f.store.session(rig.session.id)?.agents[0].limit == past)
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .seconds(39))
        #expect(await staysFalse(for: .milliseconds(100)) { !Self.prompts(rig.f.fake).isEmpty })
        rig.clock.advance(by: .seconds(1))
        #expect(await TerminalProbe.eventually { Self.prompts(rig.f.fake) == [SessionManager.limitResumePrompt] })
    }

    /// #1399: a turn the person starts within the grace clears the limit and its timer: no extra "continue" after it.
    @Test func aTurnWithinTheGraceCancelsTheResume() async throws {
        let rig = try await rig(enabled: true)
        defer { rig.f.temp.remove() }
        try await limited(rig)
        rig.clock.advance(by: .seconds(3600))
        try await rig.f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "mine"))
        #expect(await TerminalProbe.eventually { Self.prompts(rig.f.fake) == ["go", "mine"] })
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isInTurn(rig.agent) })
        #expect(await rig.f.agents.limitTimerCount == 0)
        rig.clock.advance(by: AgentSupervisor.limitResumeGrace)
        #expect(await staysFalse(for: .milliseconds(200)) { Self.prompts(rig.f.fake).count > 2 })
    }

    @Test func aLimitAlreadyOverWhenReportedIsNeverStoredSoItNeverResumesAgain() async throws {
        let rig = try await rig(enabled: true)
        defer { rig.f.temp.remove() }
        let past = AgentLimit(kind: .session, resetsAt: ManagerFixture.now.addingTimeInterval(-60))
        try await rig.f.store.updateSession(rig.session.id) { $0.agents[0].limit = past }
        try rig.f.fake.enqueue(FakeLine.textTurn(reply: "Back"))
        await rig.f.agents.restoreLimits()
        #expect(await TerminalProbe.eventually { Self.prompts(rig.f.fake) == [SessionManager.limitResumePrompt] })
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isInTurn(rig.agent) })
        // The resumed turn hits the limit again with a reset time that is already past: no second resume within the cooldown.
        await rig.f.agents.recordForTesting(.limitReached(past), agent: rig.agent, session: rig.session.id)
        #expect(await TerminalProbe.eventually { await rig.f.store.session(rig.session.id)?.agents[0].limit == nil })
        #expect(await staysFalse(for: .milliseconds(200)) { Self.prompts(rig.f.fake).count > 1 })
    }
}
