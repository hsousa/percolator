import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite struct DaemonStoreAccountTests {
    static func account(_ id: AccountID, _ label: String? = nil, needsReauth: Bool = false) -> Account {
        Account(id: id, label: label ?? id.capitalized, needsReauth: needsReauth, createdAt: Date(timeIntervalSince1970: 0))
    }

    private func connected(_ welcome: Welcome, _ handler: @escaping @Sendable (Request) -> Response = { _ in .failure(ProtocolError(code: .invalidRequest, message: "unexpected")) }) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: welcome, responder: handler)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    @Test(.timeLimit(.minutes(1)))
    func welcomePopulatesAccountsAndTheEventReplacesThem() async {
        let (store, link) = await connected(Fixtures.welcome(accounts: [Self.account("default")]))
        #expect(store.accounts.map(\.id) == ["default"])
        link.emit(1, .accountsUpdated([Self.account("default"), Self.account("work")]))
        await waitUntil { store.accounts.count == 2 }
        #expect(store.accounts.map(\.id) == ["default", "work"])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func intentsSendTheRightRequestsAndLeaveAccountsToTheEvent() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let work = Self.account("work")
        let info = TerminalInfo(id: TerminalID(host: Fixtures.host, local: "t"), name: "Login", command: "claude", cwd: "/w", createdAt: Date(timeIntervalSince1970: 0))
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { request in
            switch request {
            case .accountCreate, .accountRename, .accountRefresh: .account(work)
            case .accountRemove: .accepted
            case .accountLoginTerminal: .terminal(info)
            case .sessionSetAccount: .session(session)
            case .projectSetDefaultAccount: .project(project)
            case .sessionCreate: .session(session)
            default: .failure(ProtocolError(code: .invalidRequest, message: "unexpected"))
            }
        }
        #expect(try await store.createAccount(label: "Work") == work)
        try await store.renameAccount("work", label: "Job")
        try await store.removeAccount("work", force: true)
        try await store.refreshAccount("work")
        #expect(try await store.accountLoginTerminal("work") == info)
        try await store.setSessionAccount(session.id, accountID: "work")
        try await store.setProjectDefaultAccount(project.id, accountID: nil)
        try await store.createSession(projectID: project.id, name: "n", workspace: nil, accountID: "work")
        #expect(link.requests == [
            .accountCreate(AccountCreateParams(label: "Work")),
            .accountRename(AccountRenameParams(accountID: "work", label: "Job")),
            .accountRemove(AccountRemoveParams(accountID: "work", force: true)),
            .accountRefresh(AccountTarget(accountID: "work")),
            .accountLoginTerminal(AccountTarget(accountID: "work")),
            .sessionSetAccount(SetAccountParams(sessionID: session.id, accountID: "work")),
            .projectSetDefaultAccount(SetProjectAccountParams(projectID: project.id, accountID: nil)),
            .sessionCreate(SessionCreateParams(projectID: project.id, name: "n", workspace: nil, accountID: "work")),
        ])
        #expect(store.accounts.isEmpty)
        await store.stop()
    }

    @Test func displayLabelsAndStatuses() {
        let accounts = [Self.account("default", "Default"), Self.account("work", "Work", needsReauth: true)]
        #expect(AccountDisplay.label(for: nil, in: []) == "Default")
        #expect(AccountDisplay.label(for: "default", in: accounts) == "Default")
        #expect(AccountDisplay.label(for: "work", in: accounts) == "Work")
        #expect(AccountDisplay.label(for: "gone", in: accounts) == "Unavailable account")
        #expect(AccountDisplay.status(for: "work", in: accounts) == .needsReauth)
        #expect(AccountDisplay.status(for: "default", in: accounts) == .ok)
        #expect(AccountDisplay.status(for: nil, in: accounts) == .ok)
        #expect(AccountDisplay.status(for: "gone", in: accounts) == .unavailable)
    }

    @Test func theBadgeShowsOnceAnAccountExistsOrThePinIsntDefault() {
        #expect(!AccountDisplay.showsBadge(for: nil, in: []))
        #expect(!AccountDisplay.showsBadge(for: "default", in: []))
        #expect(AccountDisplay.showsBadge(for: "gone", in: []))
        #expect(AccountDisplay.showsBadge(for: nil, in: [Self.account("work", "Work")]))
    }

    @Test func aSessionIsLockedOnceAnAgentHasAClaudeSession() {
        let project = Fixtures.project()
        var session = Fixtures.session("main", in: project)
        #expect(!AccountDisplay.isLocked(session))
        session.agents[0].claudeSessionID = "abc"
        #expect(AccountDisplay.isLocked(session))
    }
}
