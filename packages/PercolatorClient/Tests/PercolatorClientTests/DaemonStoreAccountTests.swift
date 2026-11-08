import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreAccountTests {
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
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { request in
            switch request {
            case .accountCreate, .accountRename, .accountRefresh: .account(work)
            case .accountRemove: .accepted
            case .sessionSetAccount: .session(session)
            case .projectSetDefaultAccount: .project(project)
            case .projectSetDefault(let params):
                { var updated = project; updated.defaultProvider = params.provider; updated.defaultAccountID = params.accountID; return .project(updated) }()
            case .sessionCreate: .sessionCreated(SessionCreated(session: session))
            default: .failure(ProtocolError(code: .invalidRequest, message: "unexpected"))
            }
        }
        #expect(try await store.createAccount(label: "Work") == work)
        try await store.renameAccount("work", label: "Job")
        try await store.removeAccount("work", force: true)
        try await store.refreshAccount("work")
        try await store.setSessionAccount(session.id, accountID: "work")
        try await store.setSessionAccount(session.id, accountID: nil, restart: true)
        try await store.setProjectDefaultAccount(project.id, accountID: nil)
        try await store.setProjectDefault(project.id, provider: "codex", accountID: "default:codex")
        #expect(store.projects.first?.defaultProvider == "codex")
        #expect(store.projects.first?.defaultAccountID == "default:codex")
        try await store.createSession(projectID: project.id, name: "n", workspace: nil, accountID: "work")
        #expect(link.intents == [
            .accountCreate(AccountCreateParams(label: "Work")),
            .accountRename(AccountRenameParams(accountID: "work", label: "Job")),
            .accountRemove(AccountRemoveParams(accountID: "work", force: true)),
            .accountRefresh(AccountTarget(accountID: "work")),
            .sessionSetAccount(SetAccountParams(sessionID: session.id, accountID: "work")),
            .sessionSetAccount(SetAccountParams(sessionID: session.id, accountID: nil, restart: true)),
            .projectSetDefaultAccount(SetProjectAccountParams(projectID: project.id, accountID: nil)),
            .projectSetDefault(SetProjectDefaultParams(projectID: project.id, provider: "codex", accountID: "default:codex")),
            .sessionCreate(SessionCreateParams(projectID: project.id, name: "n", workspace: nil, accountID: "work")),
        ])
        #expect(store.accounts.isEmpty)
        await store.stop()
    }

    @Test func displayLabelsAndStatuses() {
        let accounts = [Self.account("default", "System"), Self.account("work", "Work", needsReauth: true)]
        #expect(AccountDisplay.label(for: nil, in: []) == "System")
        #expect(AccountDisplay.label(for: "default", in: accounts) == "System")
        #expect(AccountDisplay.label(for: "work", in: accounts) == "Work")
        #expect(AccountDisplay.label(for: "gone", in: accounts) == "Unavailable account")
        #expect(AccountDisplay.status(for: "work", in: accounts) == .needsReauth)
        #expect(AccountDisplay.status(for: "default", in: accounts) == .ok)
        #expect(AccountDisplay.status(for: nil, in: accounts) == .ok)
        #expect(AccountDisplay.status(for: "gone", in: accounts) == .unavailable)
    }

    @Test func theBadgeShowsOnlyWhenTheAccountDeviatesFromTheDefault() {
        let work = Self.account("work", "Work")
        #expect(!AccountDisplay.showsBadge(for: nil, projectDefault: nil, globalDefault: nil, in: []))
        #expect(!AccountDisplay.showsBadge(for: "default", projectDefault: nil, globalDefault: nil, in: [work]))
        #expect(!AccountDisplay.showsBadge(for: "work", projectDefault: "work", globalDefault: nil, in: [work]))
        #expect(AccountDisplay.showsBadge(for: "work", projectDefault: nil, globalDefault: nil, in: [work]))
        #expect(AccountDisplay.showsBadge(for: nil, projectDefault: "work", globalDefault: nil, in: [work]))
        #expect(AccountDisplay.showsBadge(for: "gone", projectDefault: "gone", globalDefault: nil, in: []))
    }

    @Test func theBadgeShowsForAnAccountThatNeedsSigningInAgainEvenAsTheDefault() {
        var work = Self.account("work", "Work")
        work.needsReauth = true
        #expect(AccountDisplay.showsBadge(for: "work", projectDefault: "work", globalDefault: nil, in: [work]))
    }

    @Test func theBadgeFollowsTheGlobalDefault() {
        let work = Self.account("work", "Work")
        #expect(!AccountDisplay.showsBadge(for: "work", projectDefault: nil, globalDefault: "work", in: [work]))
        #expect(AccountDisplay.showsBadge(for: nil, projectDefault: nil, globalDefault: "work", in: [work]))
        #expect(!AccountDisplay.showsBadge(for: nil, projectDefault: "default", globalDefault: "work", in: [work]))
        #expect(AccountDisplay.showsBadge(for: "work", projectDefault: "default", globalDefault: "work", in: [work]))
        #expect(!AccountDisplay.showsBadge(for: "work", projectDefault: "work", globalDefault: nil, in: [work]))
        var reauth = work
        reauth.needsReauth = true
        #expect(AccountDisplay.showsBadge(for: "work", projectDefault: nil, globalDefault: "work", in: [reauth]))
    }

    @Test func effectiveDefaultPrefersTheProjectThenTheGlobal() {
        #expect(AccountDisplay.effectiveDefault(project: nil, global: nil) == nil)
        #expect(AccountDisplay.effectiveDefault(project: nil, global: "work") == "work")
        #expect(AccountDisplay.effectiveDefault(project: "default", global: "work") == nil)
        #expect(AccountDisplay.effectiveDefault(project: "other", global: "work") == "other")
        #expect(AccountDisplay.effectiveDefault(project: nil, global: "default") == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func theGlobalDefaultComesFromTheWelcomeAndTheEventAndResetsOnReconnect() async {
        let connector = ScriptedConnector()
        var welcome = Fixtures.welcome(accounts: [Self.account("work")])
        welcome.snapshot.defaultAccountID = "work"
        let first = ScriptedLink(welcome: welcome, responder: { _ in .accepted })
        let second = ScriptedLink(welcome: Fixtures.welcome(accounts: [Self.account("work")]), responder: { _ in .accepted })
        connector.enqueue(first)
        connector.enqueue(second)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(store.defaultAccountID == "work")
        first.emit(1, .accountsDefault(DefaultAccount(accountID: nil)))
        await waitUntil { store.defaultAccountID == nil }
        first.emit(2, .accountsDefault(DefaultAccount(accountID: "work")))
        await waitUntil { store.defaultAccountID == "work" }

        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        #expect(store.defaultAccountID == "work")
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.defaultAccountID == nil }
        #expect(store.defaultAccountID == nil)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func setDefaultAccountSendsTheRequestAndLeavesTheMirrorToTheEvent() async throws {
        let (store, link) = await connected(Fixtures.welcome(accounts: [Self.account("work")])) { request in
            if case .accountSetDefault = request { return .defaultAccount(DefaultAccount(accountID: "work")) }
            return .failure(ProtocolError(code: .invalidRequest, message: "unexpected"))
        }
        try await store.setDefaultAccount("work")
        #expect(link.intents == [.accountSetDefault(SetDefaultAccountParams(accountID: "work"))])
        #expect(store.defaultAccountID == nil)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func setDefaultAccountThrowsOnAnUnexpectedAnswer() async {
        let (store, _) = await connected(Fixtures.welcome()) { _ in .accepted }
        await #expect(throws: ClientError.unexpectedResponse) { try await store.setDefaultAccount(nil) }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func setDefaultAccountPropagatesTheDaemonsRefusal() async {
        let refusal = ProtocolError(code: .accountUnavailable, message: "gone")
        let (store, _) = await connected(Fixtures.welcome()) { _ in .failure(refusal) }
        await #expect(throws: refusal) { try await store.setDefaultAccount("gone") }
        await store.stop()
    }

    @Test func aSessionIsLockedOnceAnAgentHasAClaudeSession() {
        let project = Fixtures.project()
        var session = Fixtures.session("main", in: project)
        #expect(!AccountDisplay.isLocked(session))
        session.agents[0].conversationID = "abc"
        #expect(AccountDisplay.isLocked(session))
    }
}
