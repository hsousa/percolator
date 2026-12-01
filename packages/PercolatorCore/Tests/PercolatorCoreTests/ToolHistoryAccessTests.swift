import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `history.search` / `history.read` from a tool (#1150, ADR 0037): the whole host by default, the caller's own project
/// under `agent.historyAccess: project` (forced, never widened), nothing when `off`; never another host's ids.
@Suite(.timeLimit(.minutes(1))) struct ToolHistoryAccessTests {
    struct Rig {
        let f: ManagerFixture
        let handler: RequestHandler
        let mine: Session
        let sibling: Session
        let elsewhere: Session
        let scope: ToolScope
    }

    static func rig(access: String? = nil) async throws -> Rig {
        let f = try await ManagerFixture.make(recordConversations: true)
        if let access {
            let text = try String(contentsOf: f.paths.configFile, encoding: .utf8)
            let spliced = #"{"agent": {"historyAccess": "\#(access)"}, "# + text.dropFirst()
            try spliced.write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        }
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        let mine = try await f.rootSession(named: "mine")
        let sibling = try await f.rootSession(in: mine.projectID, named: "sibling")
        let otherRepo = try await GitFixture.makeRepository(in: f.temp.url, name: "other")
        let otherProject = try await f.manager.addProject(path: otherRepo.path)
        let elsewhere = try await f.rootSession(in: otherProject.id, named: "elsewhere")
        for (session, words) in [(mine, "needle mine"), (sibling, "needle sibling"), (elsewhere, "needle elsewhere")] {
            let agent = session.agents[0].id
            f.agents.hub.publish(HistorySearchTests.said(words), for: agent)
            f.agents.hub.publish(ConversationLogTests.turnEnd(), for: agent)
            f.agents.conversations.recorder.finish(agent)
        }
        return Rig(f: f, handler: handler, mine: mine, sibling: sibling, elsewhere: elsewhere, scope: ToolScope(sessionID: mine.id, agentID: mine.agents[0].id))
    }

    func scoped(_ rig: Rig, _ request: Request) async -> Response {
        await rig.handler.handle(request, connection: UUID(), isRemote: false, scope: rig.scope)
    }

    func hits(_ response: Response, sourceLocation: SourceLocation = #_sourceLocation) -> [HistorySearchHit] {
        guard case .historySearch(let results) = response else {
            Issue.record("expected historySearch, got \(response)", sourceLocation: sourceLocation)
            return []
        }
        return results.hits
    }

    func page(_ response: Response, sourceLocation: SourceLocation = #_sourceLocation) -> HistoryReadPage? {
        guard case .historyRead(let page) = response else {
            Issue.record("expected historyRead, got \(response)", sourceLocation: sourceLocation)
            return nil
        }
        return page
    }

    func expectDenied(_ response: Response, sourceLocation: SourceLocation = #_sourceLocation) {
        guard case .failure(let error) = response else {
            Issue.record("expected denial, got \(response)", sourceLocation: sourceLocation)
            return
        }
        #expect(error.message.contains("not allowed for this tool"), "\(error.message)", sourceLocation: sourceLocation)
    }

    @Test func byDefaultAToolSearchesAndReadsEveryProjectOnTheHostWithNames() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        _ = try await rig.f.manager.archiveSession(SessionArchiveParams(sessionID: rig.sibling.id, removeWorktree: false, force: true))
        // Two hits in one session: named once, both named.
        let mineAgent = rig.mine.agents[0].id
        rig.f.agents.hub.publish(HistorySearchTests.said("needle again"), for: mineAgent)
        rig.f.agents.hub.publish(ConversationLogTests.turnEnd(), for: mineAgent)
        rig.f.agents.conversations.recorder.finish(mineAgent)
        let found = hits(await scoped(rig, .historySearch(HistorySearchParams(query: "needle"))))
        #expect(Set(found.map(\.sessionID)) == [rig.mine.id, rig.sibling.id, rig.elsewhere.id])
        let elsewhere = try #require(found.first { $0.sessionID == rig.elsewhere.id })
        #expect(elsewhere.sessionName == "elsewhere")
        #expect(elsewhere.projectName == "other")
        #expect(elsewhere.archived == false)
        #expect(found.first { $0.sessionID == rig.sibling.id }?.archived == true)
        #expect(found.filter { $0.sessionID == rig.mine.id }.map(\.sessionName) == ["mine", "mine"])
        // The daemon's own refusals reach the tool as they are.
        guard case .failure(let missing) = await scoped(rig, .historyRead(HistoryReadParams(conversationID: "missing"))) else {
            Issue.record("expected notFound")
            return
        }
        #expect(missing.code == .notFound)
        let read = try #require(page(await scoped(rig, .historyRead(HistoryReadParams(sessionID: rig.elsewhere.id)))))
        #expect(read.entries.map(\.text) == ["needle elsewhere"])
        #expect(read.sessionName == "elsewhere")
        #expect(read.projectName == "other")
        // The person's search is named too (the ⌘K palette).
        let person = hits(await rig.handler.handle(.historySearch(HistorySearchParams(query: "needle", sessionID: rig.elsewhere.id))))
        #expect(person.map(\.sessionName) == ["elsewhere"])
    }

    @Test func projectAccessForcesTheCallersProjectAndRefusesTheRest() async throws {
        let rig = try await Self.rig(access: "project")
        defer { rig.f.temp.remove() }
        let found = hits(await scoped(rig, .historySearch(HistorySearchParams(query: "needle"))))
        #expect(Set(found.map(\.sessionID)) == [rig.mine.id, rig.sibling.id])
        #expect(hits(await scoped(rig, .historySearch(HistorySearchParams(query: "needle", sessionID: rig.sibling.id)))).count == 1)
        #expect(hits(await scoped(rig, .historySearch(HistorySearchParams(query: "needle", projectID: rig.mine.projectID)))).count == 2)
        expectDenied(await scoped(rig, .historySearch(HistorySearchParams(query: "needle", projectID: rig.elsewhere.projectID))))
        expectDenied(await scoped(rig, .historySearch(HistorySearchParams(query: "needle", sessionID: rig.elsewhere.id))))
        expectDenied(await scoped(rig, .historySearch(HistorySearchParams(query: "needle", agentID: rig.elsewhere.agents[0].id))))
        #expect(page(await scoped(rig, .historyRead(HistoryReadParams(agentID: rig.sibling.agents[0].id))))?.entries.count == 1)
        expectDenied(await scoped(rig, .historyRead(HistoryReadParams(sessionID: rig.elsewhere.id))))
        expectDenied(await scoped(rig, .historyRead(HistoryReadParams(agentID: rig.elsewhere.agents[0].id))))
        // A conversation id alone is checked against the conversation's own project.
        let theirs = try #require(page(await rig.handler.handle(.historyRead(HistoryReadParams(sessionID: rig.elsewhere.id)))))
        expectDenied(await scoped(rig, .historyRead(HistoryReadParams(conversationID: theirs.conversationID))))
        // A made-up id reads the same: whether another project's id exists stays hidden.
        expectDenied(await scoped(rig, .historyRead(HistoryReadParams(conversationID: "missing"))))
    }

    @Test func offRefusesBothWithTheSettingsName() async throws {
        let rig = try await Self.rig(access: "off")
        defer { rig.f.temp.remove() }
        for request in [Request.historySearch(HistorySearchParams(query: "needle")), .historyRead(HistoryReadParams(sessionID: rig.mine.id))] {
            guard case .failure(let error) = await scoped(rig, request) else { Issue.record("expected refusal"); continue }
            #expect(error.code == .permissionDenied)
            #expect(error.message.contains("agent.historyAccess"))
        }
        // The person is never limited by it.
        #expect(hits(await rig.handler.handle(.historySearch(HistorySearchParams(query: "needle")))).count == 3)
    }

    @Test func aMistakenValueReadsAsOff() async throws {
        let rig = try await Self.rig(access: "everything")
        defer { rig.f.temp.remove() }
        guard case .failure(let error) = await scoped(rig, .historySearch(HistorySearchParams(query: "needle"))) else {
            Issue.record("expected refusal")
            return
        }
        #expect(error.code == .permissionDenied)
    }

    @Test func anotherHostsIdsAreRefused() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let away = HostID(rawValue: "away")
        expectDenied(await scoped(rig, .historySearch(HistorySearchParams(query: "needle", sessionID: SessionID(host: away, local: "s")))))
        expectDenied(await scoped(rig, .historySearch(HistorySearchParams(query: "needle", agentID: AgentID(host: away, local: "a")))))
        expectDenied(await scoped(rig, .historySearch(HistorySearchParams(query: "needle", projectID: ProjectID(host: away, local: "p")))))
        expectDenied(await scoped(rig, .historyRead(HistoryReadParams(sessionID: SessionID(host: away, local: "s")))))
        expectDenied(await scoped(rig, .historyRead(HistoryReadParams(agentID: AgentID(host: away, local: "a")))))
    }
}
