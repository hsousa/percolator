import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite struct RequestHandlerAccountTests {
    private func handler(_ f: ManagerFixture) -> RequestHandler {
        RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, accounts: f.accountService(),
            hostID: ManagerFixture.host, daemonVersion: "test"
        )
    }

    @Test(.timeLimit(.minutes(1)))
    func routesTheAccountRequests() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = handler(f)

        guard case let .account(work) = await h.handle(.accountCreate(AccountCreateParams(label: "Work"))) else {
            Issue.record("expected an account"); return
        }
        #expect(work.label == "Work")
        guard case let .accounts(list) = await h.handle(.accountList) else { Issue.record("expected accounts"); return }
        #expect(list == [work])
        guard case let .account(renamed) = await h.handle(.accountRename(AccountRenameParams(accountID: work.id, label: "Job"))) else {
            Issue.record("expected an account"); return
        }
        #expect(renamed.label == "Job")
        guard case let .account(refreshed) = await h.handle(.accountRefresh(AccountTarget(accountID: work.id))) else {
            Issue.record("expected an account"); return
        }
        #expect(refreshed == renamed)

        guard case let .project(project) = await h.handle(.projectAdd(ProjectAddParams(path: f.repo.path))) else {
            Issue.record("expected a project"); return
        }
        guard case let .project(defaulted) = await h.handle(.projectSetDefaultAccount(SetProjectAccountParams(projectID: project.id, accountID: work.id))) else {
            Issue.record("expected a project"); return
        }
        #expect(defaulted.defaultAccountID == work.id)
        guard case let .session(session) = await h.handle(.sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))) else {
            Issue.record("expected a session"); return
        }
        #expect(session.accountID == work.id)
        guard case let .session(repinned) = await h.handle(.sessionSetAccount(SetAccountParams(sessionID: session.id, accountID: nil))) else {
            Issue.record("expected a session"); return
        }
        #expect(repinned.accountID == nil)

        guard case let .terminal(login) = await h.handle(.accountLoginTerminal(AccountTarget(accountID: work.id))) else {
            Issue.record("expected a terminal"); return
        }
        guard case .accepted = await h.handle(.terminalClose(TerminalTarget(terminalID: login.id))) else {
            Issue.record("expected the login terminal to close"); return
        }

        _ = await h.handle(.sessionSetAccount(SetAccountParams(sessionID: session.id, accountID: work.id)))
        guard case let .failure(refused) = await h.handle(.accountRemove(AccountRemoveParams(accountID: work.id, force: false))) else {
            Issue.record("expected a refusal"); return
        }
        #expect(refused.code == .accountInUse)
        guard case .accepted = await h.handle(.accountRemove(AccountRemoveParams(accountID: work.id, force: true))) else {
            Issue.record("expected the removal to go through"); return
        }
    }

    @Test func accountRequestsFailWithoutAnAccountService() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, daemonVersion: "test")
        guard case let .failure(error) = await h.handle(.accountList) else { Issue.record("expected a failure"); return }
        #expect(error.code == .invalidRequest)
    }
}
