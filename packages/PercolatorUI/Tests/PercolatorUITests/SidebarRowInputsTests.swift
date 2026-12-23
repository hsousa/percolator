import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct SidebarRowInputsTests {
    private static let host = HostID(rawValue: "mac")
    private static let project = Project(id: ProjectID(host: host, local: "p"), name: "demo", path: "/demo", isGitRepository: true)

    private static func session(
        _ name: String, status: SessionStatus = .idle, workspace: Workspace = .root, accountID: AccountID? = nil,
        pending: PendingRequestSummary? = nil
    ) -> Session {
        var agent = Agent(id: AgentID(host: host, local: "a-\(name)"), conversationID: "c-\(name)", previousConversationIDs: [])
        agent.pendingRequest = pending
        agent.accountID = accountID
        return Session(
            id: SessionID(host: host, local: "s-\(name)"), projectID: project.id, name: name, workspace: workspace,
            status: status, agents: [agent], createdAt: Date(timeIntervalSince1970: 0),
            lastActivityAt: Date(timeIntervalSince1970: 0)
        )
    }

    /// The sidebar's rows for `sessions` home excluded.
    private static func rows(_ sessions: [Session]) -> [SidebarModel.Row] {
        SidebarModel(projects: [project], sessions: sessions).sections.flatMap(\.rows)
    }

    private static func account(_ id: AccountID, needsReauth: Bool = false) -> Account {
        var account = Account(id: id, label: id.capitalized, email: nil, createdAt: Date(timeIntervalSince1970: 0))
        account.needsReauth = needsReauth
        return account
    }

    @Test func aWorktreeRowCarriesItsCreationBranchAndTheRootNone() throws {
        let worktree = Self.session("feature", workspace: .worktree(path: "/w", branch: "feat/x", baseRef: "main", owned: true))
        let row = try #require(Self.rows([worktree]).first)
        let content = SidebarRowInputs.content(for: row, session: worktree)
        #expect(content.branch == "feat/x")
        #expect(content.name == "feature")
        #expect(content.account == nil)
        #expect(SidebarRowInputs.fallbackBranch(of: Self.session("root")) == nil)
        let detached = Self.session("d", workspace: .worktree(path: "/d", branch: nil, baseRef: nil, owned: true))
        #expect(SidebarRowInputs.fallbackBranch(of: detached) == nil)
        // No session in the store (not loaded yet): the row alone.
        #expect(SidebarRowInputs.content(for: row, session: nil).branch == nil)
    }

    @Test func theSharedFolderFlagReachesTheContentAndAHomeCarriesItsAccount() throws {
        let shared = [Self.session("a"), Self.session("b")]
        let rows = Self.rows(shared)
        try #require(rows.count == 2)
        #expect(rows.allSatisfy { $0.sharedWorkspace })
        #expect(SidebarRowInputs.content(for: rows[0], session: shared[0]).sharedWorkspace)
        let alone = try #require(Self.rows([Self.session("solo")]).first)
        #expect(!SidebarRowInputs.content(for: alone, session: nil).sharedWorkspace)

        // A session row's content takes the account like a session row's.
        let badge = SidebarAccountBadge(label: "Work", needsAttention: false, providerName: "Claude")
        #expect(SidebarRowInputs.content(for: alone, session: nil, account: badge).account == badge)
    }

    @Test func onlyAnApprovalIsAnsweredFromTheRowWhateverItsCount() throws {
        let approval = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash", detail: "ls", count: 3)
        let waiting = try #require(Self.rows([Self.session("w", status: .waiting, pending: approval)]).first)
        #expect(SidebarRowInputs.respondableRequest(waiting) == "r1")
        #expect(SidebarRowInputs.content(for: waiting, session: nil).pending?.count == 3)

        let question = PendingRequestSummary(requestID: "q1", kind: .question, tool: "AskUserQuestion")
        let asking = try #require(Self.rows([Self.session("q", status: .waiting, pending: question)]).first)
        #expect(SidebarRowInputs.respondableRequest(asking) == nil)
        let idle = try #require(Self.rows([Self.session("i")]).first)
        #expect(SidebarRowInputs.respondableRequest(idle) == nil)
    }

    @Test func theAccountIsNamedOnlyWhenItIsNotTheDefaultOrNeedsAttention() {
        let accounts = [Self.account("work"), Self.account("stale", needsReauth: true)]
        func badge(_ session: Session, projectDefault: AccountID? = nil) -> SidebarAccountBadge? {
            SidebarRowInputs.account(
                for: session, projectDefault: projectDefault, globalDefaults: [:], accounts: accounts
            ) { _ in "Claude" }
        }
        #expect(badge(Self.session("system")) == nil, "the System default is never named")
        #expect(badge(Self.session("work", accountID: "work")) == SidebarAccountBadge(label: "Work", needsAttention: false, providerName: "Claude"))
        #expect(badge(Self.session("work", accountID: "work"), projectDefault: "work") == nil, "the project's default isn't named")
        #expect(badge(Self.session("stale", accountID: "stale"), projectDefault: "stale")?.needsAttention == true, "attention always shows")
        #expect(badge(Self.session("gone", accountID: "gone"))?.needsAttention == true)
    }
}
