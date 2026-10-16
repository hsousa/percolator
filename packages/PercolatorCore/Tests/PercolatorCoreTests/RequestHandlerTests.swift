import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite struct RequestHandlerTests {
    func handler(_ f: ManagerFixture) -> RequestHandler {
        RequestHandler(manager: f.manager, store: f.store, agents: f.agents, hostID: ManagerFixture.host, daemonVersion: "test")
    }

    @Test func helloReturnsWelcomeWithSnapshot() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let response = await handler(f).handle(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test)))
        guard case let .welcome(welcome) = response else { Issue.record("expected welcome, got \(response)"); return }
        #expect(welcome.hostID == ManagerFixture.host)
        #expect(welcome.daemonVersion == "test")
        #expect(welcome.snapshot.projects == [project])
        #expect(welcome.seq == f.hub.lastSeq)
    }

    @Test func helloWithWrongVersionFails() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let response = await handler(f).handle(.hello(Hello(protocolVersion: 999, clientKind: .test)))
        guard case let .failure(error) = response else { Issue.record("expected failure"); return }
        #expect(error.code == .versionMismatch)
    }

    @Test func domainErrorsBecomeFailures() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let missing = SessionCreateParams(projectID: ProjectID(host: ManagerFixture.host, local: "nope"), name: "x", workspace: .root)
        let response = await handler(f).handle(.sessionCreate(missing))
        guard case let .failure(error) = response else { Issue.record("expected failure"); return }
        #expect(error.code == .notFound)
    }

    @Test func routesProjectAndSessionRequests() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = handler(f)
        guard case let .project(project) = await h.handle(.projectAdd(ProjectAddParams(path: f.repo.path))) else {
            Issue.record("expected project"); return
        }
        guard case let .session(session) = await h.handle(.sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))) else {
            Issue.record("expected session"); return
        }
        guard case let .session(archived) = await h.handle(.sessionArchive(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))) else {
            Issue.record("expected session"); return
        }
        #expect(archived.status == .archived)
    }

    @Test(.timeLimit(.minutes(1)))
    func routesAgentRequests() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let h = handler(f)
        try f.fake.enqueue(FakeLine.textTurn(reply: "ok"))
        #expect(await h.handle(.agentPrompt(AgentPromptParams(agentID: agent, text: "hi"))) == .accepted)
        #expect(await h.handle(.agentInterrupt(AgentTarget(agentID: agent))) == .accepted)
        guard case let .failure(noRequest) = await h.handle(.agentRespond(AgentRespondParams(agentID: agent, requestID: "nope", decision: .allow))) else {
            Issue.record("expected failure"); return
        }
        #expect(noRequest.code == .notFound)
        guard case let .failure(noAgent) = await h.handle(.agentInterrupt(AgentTarget(agentID: AgentID(host: ManagerFixture.host, local: "nope")))) else {
            Issue.record("expected failure"); return
        }
        #expect(noAgent.code == .notFound)
        await f.agents.stop([agent])
    }
}
