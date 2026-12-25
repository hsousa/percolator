import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// The project page's Overview (#892): header, counts, defaults wording, archived history.
@Suite(.timeLimit(.minutes(1))) struct ProjectPageModelTests {
    static let project = Fixtures.project()
    static let other = Fixtures.project("other")
    static let work: AccountID = "acct-work"
    static let accounts = [Account(id: work, label: "work", createdAt: Date(timeIntervalSince1970: 0))]

    static func model(
        _ project: Project = project, sessions: [Session], globalDefaults: [ProviderID: AccountID] = [:], landingApprovals: Set<SessionID> = []
    ) -> ProjectPageModel {
        ProjectPageModel(
            project: project, sessions: sessions, accounts: accounts, globalDefaults: globalDefaults,
            landingApprovals: landingApprovals,
            providerName: { $0 == .codex ? "Codex" : "Claude" }
        )
    }

    static func pending(_ session: Session) -> Session {
        var session = session
        session.agents[0].pendingRequest = PendingRequestSummary(requestID: "r", kind: .approval, tool: "Bash", detail: "ls")
        return session
    }

    @Test func headerIsTheNameAndPathWithTheRootBranch() {
        var root = Fixtures.session("root", in: Self.project)
        root.git = GitSummary(branch: "main")
        let model = Self.model(sessions: [root])
        #expect(model.title == "demo")
        #expect(model.location == "/tmp/demo · main")
    }

    @Test func withoutALiveRootTheLocationIsThePath() {
        var tree = Fixtures.session("tree", in: Self.project, workspace: .worktree(path: "/tmp/w", branch: "b", baseRef: nil, owned: true))
        tree.git = GitSummary(branch: "b")
        var archivedRoot = Fixtures.session("old", in: Self.project, status: .archived)
        archivedRoot.git = GitSummary(branch: "main")
        #expect(Self.model(sessions: [tree, archivedRoot]).location == "/tmp/demo")
    }

    @Test func countsLiveSessionsAndThoseThatNeedYouInThisProjectOnly() {
        let sessions = [
            Fixtures.session("a", in: Self.project),
            Self.pending(Fixtures.session("b", in: Self.project)),
            Self.pending(Fixtures.session("c", in: Self.project, status: .archived)),
            Self.pending(Fixtures.session("d", in: Self.other)),
        ]
        let model = Self.model(sessions: sessions)
        #expect(model.liveCount == 2)
        #expect(model.needsYouCount == 1)
        #expect(model.liveSummary == "2 · 1 needs you")
        let held = Self.model(sessions: sessions, landingApprovals: [sessions[0].id, sessions[1].id, sessions[2].id])
        #expect(held.needsYouCount == 2, "work to approve counts, each live session once")
        #expect(Self.model(sessions: [Fixtures.session("a", in: Self.project)]).liveSummary == "1")
        #expect(Self.model(sessions: []).liveSummary == "0")
    }

    @Test func worktreesShowForAGitProjectOnly() {
        var git = Self.project
        git.worktreePool = WorktreePoolCounts(free: 3, held: 6)
        #expect(Self.model(git, sessions: []).worktrees == "6 held · 3 free")
        var unknown = Self.project
        unknown.worktreePool = nil
        #expect(Self.model(unknown, sessions: []).worktrees == "0 held · 0 free")
        var folder = Self.project
        folder.isGitRepository = false
        folder.worktreePool = WorktreePoolCounts(free: 1, held: 1)
        #expect(Self.model(folder, sessions: []).worktrees == nil)
    }

    @Test func defaultsNameProviderAccountAndWorkspace() {
        #expect(Self.model(sessions: []).defaults == "Claude · System · Worktree")
        var project = Self.project
        project.defaultProvider = .codex
        project.defaultAccountID = Self.work
        var settings = ProjectSettings(sharedAvailable: true)
        settings.entries[.defaultWorkspace] = .init(user: .string("root"))
        project.settings = settings
        #expect(Self.model(project, sessions: []).defaults == "Codex · work · Project Folder")
    }

    @Test func defaultsFallBackToTheProvidersGlobalAccount() {
        #expect(Self.model(sessions: [], globalDefaults: [.claude: Self.work]).defaults == "Claude · work · Worktree")
        // Another provider's global default is not this project's.
        #expect(Self.model(sessions: [], globalDefaults: [.codex: Self.work]).defaults == "Claude · System · Worktree")
    }

    @Test func aFolderProjectsDefaultsHaveNoWorkspace() {
        var folder = Self.project
        folder.isGitRepository = false
        #expect(Self.model(folder, sessions: []).defaults == "Claude · System")
    }

    /// A session passed twice (the store's sidebar list and its archived list both hold archived ones) is one row; the
    /// later copy (the archived list's, the one kept current) wins.
    @Test func aSessionListedTwiceCountsOnce() {
        var older = Fixtures.session("old", in: Self.project, status: .archived)
        older.name = "stale"
        let current = Fixtures.session("old", in: Self.project, status: .archived)
        let live = Fixtures.session("live", in: Self.project)
        let model = Self.model(sessions: [older, live, live, current])
        #expect(model.history.map(\.name) == ["old"])
        #expect(model.liveCount == 1)
    }

    @Test func historyIsThisProjectsArchivedSessionsNewestFirstThenByID() {
        let sessions = [
            Fixtures.session("old", in: Self.project, status: .archived, activity: 10),
            Fixtures.session("new", in: Self.project, status: .archived, activity: 30),
            Fixtures.session("tieB", in: Self.project, status: .archived, activity: 20),
            Fixtures.session("tieA", in: Self.project, status: .archived, activity: 20),
            Fixtures.session("live", in: Self.project, activity: 99),
            Fixtures.session("elsewhere", in: Self.other, status: .archived, activity: 50),
            Fixtures.session("tree", in: Self.project, status: .archived, activity: 5,
                             workspace: .worktree(path: "/tmp/w", branch: "feature", baseRef: nil, owned: true)),
        ]
        let history = Self.model(sessions: sessions).history
        #expect(history.map(\.name) == ["new", "tieA", "tieB", "old", "tree"])
        #expect(history.last?.branch == "feature")
        #expect(history.first?.branch == nil)
    }

    @Test func thePageHasOverviewThenSettings() {
        #expect(ProjectPageTab.allCases == [.overview, .settings])
        #expect(ProjectPageTab.allCases.map(\.title) == ["Overview", "Settings"])
    }
}
