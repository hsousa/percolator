import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #698: `session.report` stores the agent's outcome on its session; a new turn clears it.
@Suite(.timeLimit(.minutes(1))) struct SessionReportTests {
    private func expectCode(_ code: ProtocolError.Code, _ body: () async throws -> Session) async {
        do {
            let session = try await body()
            Issue.record("expected \(code), got \(session.name)")
        } catch let error as ProtocolError {
            #expect(error.code == code, "\(error.message)")
        } catch {
            Issue.record("expected a ProtocolError, got \(error)")
        }
    }

    @Test func aReportIsStoredPublishedAndStamped() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        var events = f.hub.subscribe().makeAsyncIterator()

        let reported = try await f.manager.reportSession(SessionReportParams(sessionID: session.id, state: .blocked, summary: "needs the key"))
        #expect(reported.outcome == SessionOutcome(state: .blocked, summary: "needs the key", at: ManagerFixture.now))
        #expect(await f.store.session(session.id) == reported)
        guard case let .sessionUpserted(published)? = await events.next()?.event else { Issue.record("expected session.upserted"); return }
        #expect(published.outcome == reported.outcome)
    }

    @Test func aLaterReportReplacesTheEarlierOne() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        _ = try await f.manager.reportSession(SessionReportParams(sessionID: session.id, state: .blocked, summary: "stuck"))
        let second = try await f.manager.reportSession(SessionReportParams(sessionID: session.id, state: .done, summary: "unstuck"))
        #expect(second.outcome?.state == .done)
        #expect(second.outcome?.summary == "unstuck")
    }

    @Test func theSummaryIsTrimmedToOneLine() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let reported = try await f.manager.reportSession(
            SessionReportParams(sessionID: session.id, state: .done, summary: "  Fixed it.\n\n  Tests\tgreen  \r\n"))
        #expect(reported.outcome?.summary == "Fixed it. Tests green")
    }

    @Test func theSummaryIsCappedAtTheLimit() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let long = String(repeating: "é", count: SessionOutcome.maxSummaryLength + 50)
        let reported = try await f.manager.reportSession(SessionReportParams(sessionID: session.id, state: .failed, summary: long))
        #expect(reported.outcome?.summary.count == SessionOutcome.maxSummaryLength)
    }

    @Test(arguments: ["", "   ", "\n\t \n"])
    func anEmptySummaryIsRefused(summary: String) async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        await expectCode(.invalidRequest) {
            try await f.manager.reportSession(SessionReportParams(sessionID: session.id, state: .done, summary: summary))
        }
        #expect(await f.store.session(session.id)?.outcome == nil)
    }

    @Test func anUnknownSessionIsNotFound() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let missing = SessionID(host: ManagerFixture.host, local: "nope")
        await expectCode(.notFound) {
            try await f.manager.reportSession(SessionReportParams(sessionID: missing, state: .done, summary: "x"))
        }
    }

    @Test func anArchivedSessionRefusesAReport() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        await expectCode(.invalidRequest) {
            try await f.manager.reportSession(SessionReportParams(sessionID: session.id, state: .done, summary: "x"))
        }
    }

    @Test(.timeLimit(.minutes(1)), arguments: SessionOutcomeState.allCases)
    func startingAnotherTurnClearsTheOutcome(state: SessionOutcomeState) async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue([
            "#await", FakeLine.initialize(), FakeLine.text("one"), FakeLine.result("one"),
            "#await", FakeLine.text("two", messageID: "msg_2"), FakeLine.result("two"),
        ])
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "first"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
        _ = try await f.manager.reportSession(SessionReportParams(sessionID: session.id, state: state, summary: "finished"))
        #expect(await f.store.session(session.id)?.outcome?.state == state)

        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "second"))
        var sawRunningWithoutOutcome = false
        while let event = await events.next() {
            guard case let .sessionUpserted(updated) = event.event, updated.id == session.id else { continue }
            if updated.status == .running { sawRunningWithoutOutcome = updated.outcome == nil; break }
        }
        #expect(sawRunningWithoutOutcome)
        await f.agents.stop([agent])
    }
}
