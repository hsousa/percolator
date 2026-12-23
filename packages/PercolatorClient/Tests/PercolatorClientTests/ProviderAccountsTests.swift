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

    private func agent(provider: ProviderID?, accountID: AccountID? = nil, local: String = "a") -> Agent {
        Agent(
            id: AgentID(host: Self.host, local: local), conversationID: nil, previousConversationIDs: [], provider: provider, accountID: accountID)
    }

    private func session(_ agents: [Agent]) -> Session {
        let created = Date(timeIntervalSince1970: 0)
        return Session(
            id: SessionID(host: Self.host, local: "s"), projectID: ProjectID(host: Self.host, local: "p"), name: "n",
            workspace: .root, status: .idle, agents: agents, terminals: [], createdAt: created, lastActivityAt: created)
    }

    @Test func providers() {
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

    @Test func badgeIsJudgedAgainstTheAgentsProvidersDefaults() {
        let defaults: [ProviderID: AccountID] = [.claude: "c1", Self.codex: "x1"]
        // A codex session on codex's global default: no badge, though Claude's default is another account.
        #expect(!ProviderAccounts.showsBadge(
            for: agent(provider: Self.codex, accountID: "x1"), projectDefault: nil, globalDefaults: defaults, in: Self.accounts))
        #expect(ProviderAccounts.showsBadge(
            for: agent(provider: Self.codex, accountID: nil), projectDefault: nil, globalDefaults: defaults, in: Self.accounts))
        #expect(!ProviderAccounts.showsBadge(
            for: agent(provider: nil, accountID: "c1"), projectDefault: nil, globalDefaults: defaults, in: Self.accounts))
        // A project default of another provider doesn't apply to the codex session: codex's global default does.
        #expect(!ProviderAccounts.showsBadge(
            for: agent(provider: Self.codex, accountID: "x1"), projectDefault: "c2", globalDefaults: defaults, in: Self.accounts))
        #expect(ProviderAccounts.showsBadge(
            for: agent(provider: nil, accountID: "c1"), projectDefault: "c2", globalDefaults: defaults, in: Self.accounts))
    }

    /// #1454: agents of one session have their own accounts, so its row names one only when that agent needs the person.
    @Test func aRowNamesItsOnlyAgentsAccountElseTheOneNeedingAttention() {
        var stale = Self.accounts[1]
        stale.needsReauth = true
        let accounts = [Self.accounts[0], stale]
        let (fine, signedOut) = (agent(provider: nil, accountID: "c1"), agent(provider: Self.codex, accountID: "x1", local: "b"))
        #expect(AccountDisplay.rowAgent(of: session([fine]), in: accounts) == fine)
        #expect(AccountDisplay.rowAgent(of: session([fine, signedOut]), in: accounts) == signedOut)
        #expect(AccountDisplay.rowAgent(of: session([fine, fine]), in: accounts) == nil)
        #expect(AccountDisplay.rowAgent(of: session([]), in: accounts) == nil)
    }
}
