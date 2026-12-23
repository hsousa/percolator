import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct RequestHandlerAccountTests {
    private func handler(_ f: ManagerFixture) -> RequestHandler {
        RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, accounts: f.accountService(),
            hostID: ManagerFixture.host, gate: .test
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
        guard case let .sessionCreated(sessionCreated) = await h.handle(.sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))), case let session = sessionCreated.session else {
            Issue.record("expected a session"); return
        }
        #expect(session.agents[0].accountID == work.id)
        guard case let .session(repinned) = await h.handle(.sessionSetAccount(SetAccountParams(sessionID: session.id, accountID: nil))) else {
            Issue.record("expected a session"); return
        }
        #expect(repinned.agents[0].accountID == nil)

        try f.fake.enqueue(FakeLine.loginOpening + ["#partial Paste code here if prompted > ", "#await", "#waitfile done", "#exit 0"])
        guard case let .accountLoginURL(link) = await h.handle(.accountLogin(AccountLoginParams(accountID: work.id, isNewAccount: false))) else {
            Issue.record("expected a sign-in link"); return
        }
        #expect(link == FakeLine.loginURL)
        guard case .accepted = await h.handle(.accountLoginSubmitCode(AccountLoginCodeParams(accountID: work.id, code: "abc"))) else {
            Issue.record("expected the code to go through"); return
        }
        #expect(try await f.fake.waitForStdin(count: 1) == ["abc"])
        guard case .accepted = await h.handle(.accountLoginCancel(AccountTarget(accountID: work.id))) else {
            Issue.record("expected the cancel to go through"); return
        }
        guard case let .failure(defaultRefused) = await h.handle(.accountLogin(AccountLoginParams(accountID: "default:gemini", isNewAccount: false))) else {
            Issue.record("expected a refusal"); return
        }
        #expect(defaultRefused.code == .invalidRequest)

        _ = await h.handle(.sessionSetAccount(SetAccountParams(sessionID: session.id, accountID: work.id)))
        guard case let .failure(refused) = await h.handle(.accountRemove(AccountRemoveParams(accountID: work.id, force: false))) else {
            Issue.record("expected a refusal"); return
        }
        #expect(refused.code == .accountInUse)
        guard case .accepted = await h.handle(.accountRemove(AccountRemoveParams(accountID: work.id, force: true))) else {
            Issue.record("expected the removal to go through"); return
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aNewAccountsLoginEndsWithItsConnection() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let logins = f.loginService()
        let h = RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, accounts: f.accountService(logins: logins),
            hostID: ManagerFixture.host, gate: .test
        )
        guard case let .account(work) = await h.handle(.accountCreate(AccountCreateParams(label: "Work"))) else {
            Issue.record("expected an account"); return
        }
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        let connection = UUID()
        guard case .accountLoginURL = await h.handle(.accountLogin(AccountLoginParams(accountID: work.id, isNewAccount: true)), connection: connection) else {
            Issue.record("expected a sign-in link"); return
        }
        await h.connectionEnded(UUID())
        #expect(await logins.isRunning(work.id))
        await h.connectionEnded(connection)
        #expect(await !logins.isRunning(work.id))
        #expect(await f.accounts.account(work.id) == nil)
    }

    @Test func accountRequestsFailWithoutAnAccountService() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        guard case let .failure(error) = await h.handle(.accountList) else { Issue.record("expected a failure"); return }
        #expect(error.code == .invalidRequest)
    }

    /// #1131: `push.test` goes to the daemon's sender; a bare handler has none.
    @Test func pushTestGoesToTheSenderOrIsRefusedWithoutOne() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let bare = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        guard case let .failure(error) = await bare.handle(.pushTest(PushTestParams())) else { Issue.record("expected a failure"); return }
        #expect(error == RequestHandler.pushUnavailable)
        let answered = [PushTestResult(deviceID: "d-1", outcome: .ok)]
        let wired = RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test,
            pushTest: { params in params.deviceID == "d-1" ? .pushTest(answered) : .accepted })
        #expect(await wired.handle(.pushTest(PushTestParams(deviceID: "d-1"))) == .pushTest(answered))
    }
}
