import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct ProviderAccountsTests {
    static let codex = ProviderID("codex")
    static let host = HostID(rawValue: "h")
    static let accounts = [
        Account(id: "c1", label: "C1", createdAt: Date(timeIntervalSince1970: 0)),
        Account(id: "x1", provider: "codex", label: "X1", createdAt: Date(timeIntervalSince1970: 0)),
        Account(id: "c2", label: "C2", createdAt: Date(timeIntervalSince1970: 0)),
    ]

    private func session(provider: ProviderID?, accountID: AccountID? = nil, agents: Bool = true) -> Session {
        let created = Date(timeIntervalSince1970: 0)
        var agent = Agent(id: AgentID(host: Self.host, local: "a"), conversationID: nil, previousConversationIDs: [])
        agent.provider = provider
        var session = Session(
            id: SessionID(host: Self.host, local: "s"), projectID: ProjectID(host: Self.host, local: "p"), name: "n",
            workspace: .root, status: .idle, agents: agents ? [agent] : [], terminals: [], createdAt: created,
            lastActivityAt: created)
        session.accountID = accountID
        return session
    }

    @Test func providers() {
        #expect(ProviderAccounts.provider(of: session(provider: Self.codex)) == Self.codex)
        #expect(ProviderAccounts.provider(of: session(provider: nil)) == .claude)
        #expect(ProviderAccounts.provider(of: session(provider: Self.codex, agents: false)) == .claude)
        var project = Project(id: ProjectID(host: Self.host, local: "p"), name: "p", path: "/p", isGitRepository: false)
        #expect(ProviderAccounts.provider(of: project) == .claude)
        project.defaultProvider = Self.codex
        #expect(ProviderAccounts.provider(of: project) == Self.codex)
    }

    @Test func accountsAndGlobalDefaultPerProvider() {
        #expect(ProviderAccounts.accounts(for: .claude, in: Self.accounts).map(\.id) == ["c1", "c2"])
        #expect(ProviderAccounts.accounts(for: Self.codex, in: Self.accounts).map(\.id) == ["x1"])
        #expect(ProviderAccounts.accounts(for: "gemini", in: Self.accounts).isEmpty)
        let defaults: [ProviderID: AccountID] = [.claude: "c2", Self.codex: "x1"]
        #expect(ProviderAccounts.globalDefault(for: .claude, in: defaults) == "c2")
        #expect(ProviderAccounts.globalDefault(for: Self.codex, in: defaults) == "x1")
        #expect(ProviderAccounts.globalDefault(for: Self.codex, in: [.claude: "c2"]) == nil)
    }

    @Test func applicableProjectDefault() {
        #expect(ProviderAccounts.applicableProjectDefault("c1", for: .claude, in: Self.accounts) == "c1")
        #expect(ProviderAccounts.applicableProjectDefault("c1", for: Self.codex, in: Self.accounts) == nil)
        #expect(ProviderAccounts.applicableProjectDefault("x1", for: Self.codex, in: Self.accounts) == "x1")
        #expect(ProviderAccounts.applicableProjectDefault(Account.defaultID, for: Self.codex, in: Self.accounts) == Account.defaultID)
        #expect(ProviderAccounts.applicableProjectDefault("gone", for: Self.codex, in: Self.accounts) == "gone")
        #expect(ProviderAccounts.applicableProjectDefault(nil, for: Self.codex, in: Self.accounts) == nil)
    }

    @Test func badgeIsJudgedAgainstTheSessionsProvidersDefaults() {
        let defaults: [ProviderID: AccountID] = [.claude: "c1", Self.codex: "x1"]
        // A codex session on codex's global default: no badge, though Claude's default is another account.
        #expect(!ProviderAccounts.showsBadge(
            for: session(provider: Self.codex, accountID: "x1"), projectDefault: nil, globalDefaults: defaults, in: Self.accounts))
        #expect(ProviderAccounts.showsBadge(
            for: session(provider: Self.codex, accountID: nil), projectDefault: nil, globalDefaults: defaults, in: Self.accounts))
        #expect(!ProviderAccounts.showsBadge(
            for: session(provider: nil, accountID: "c1"), projectDefault: nil, globalDefaults: defaults, in: Self.accounts))
        // A project default of another provider doesn't apply to the codex session: codex's global default does.
        #expect(!ProviderAccounts.showsBadge(
            for: session(provider: Self.codex, accountID: "x1"), projectDefault: "c2", globalDefaults: defaults, in: Self.accounts))
        #expect(ProviderAccounts.showsBadge(
            for: session(provider: nil, accountID: "c1"), projectDefault: "c2", globalDefaults: defaults, in: Self.accounts))
    }
}
