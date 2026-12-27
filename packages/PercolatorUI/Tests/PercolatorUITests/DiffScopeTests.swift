import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1154: the Diff tab's scope choice, its menu, and review marks kept per scope.
@Suite(.timeLimit(.minutes(1))) struct DiffScopeTests {
    static let first = DiffCommit(sha: String(repeating: "a", count: 40), subject: "Add the menu")
    static let second = DiffCommit(sha: String(repeating: "b", count: 40), subject: "")

    static func file(_ path: String, hash: String = "h1") -> DiffFileSummary {
        DiffFileSummary(path: path, status: .modified, additions: 1, deletions: 0, hash: hash)
    }

    @Test func aWindowStartsOnTheSessionScope() {
        #expect(DiffReviewState().scope == .session)
    }

    @Test func theMenuListsBothLiveScopesThenEachCommit() {
        let items = DiffScopeMenuModel.items(commits: [Self.first, Self.second], truncated: true)
        #expect(items.map(\.choice) == [.session, .uncommitted, .commit(Self.first.sha), .commit(Self.second.sha)])
        #expect(items.map(\.title) == ["Session", "Uncommitted", "aaaaaaa Add the menu", "bbbbbbb"])
        #expect(DiffScopeMenuModel.truncationNote(truncated: true) != nil)
        #expect(DiffScopeMenuModel.truncationNote(truncated: false) == nil)
    }

    /// #1634: a project's workspace has no start to compare with.
    @Test func aWorkspaceStartsOnUncommittedAndNeverOffersOrFallsBackToSession() {
        #expect(DiffScopeMenuModel.items(commits: [Self.first], truncated: false, offersSession: false).map(\.choice) == [.uncommitted, .commit(Self.first.sha)])
        var state = DiffReviewState(layout: .compact, offersSession: false)
        #expect(state.scope == .uncommitted && state.wrapLines)
        state.scope = .commit(Self.first.sha)
        state.keepCommits([Self.second])
        #expect(state.scope == .uncommitted)
        state.scope = .commit(Self.second.sha)
        state.openInDiff("a.swift")
        #expect(state.scope == .uncommitted && state.scrollTarget == "a.swift")
    }

    @Test func theMenuTitleNamesTheChoice() {
        #expect(DiffScopeMenuModel.title(for: .session, commits: []) == "Session")
        #expect(DiffScopeMenuModel.title(for: .uncommitted, commits: []) == "Uncommitted")
        #expect(DiffScopeMenuModel.title(for: .commit(Self.first.sha), commits: [Self.first]) == "aaaaaaa Add the menu")
        #expect(DiffScopeMenuModel.title(for: .commit(Self.second.sha), commits: []) == "bbbbbbb")
    }

    @Test func viewedMarksAndHandCollapsesBelongToTheirScope() {
        var state = DiffReviewState()
        let file = Self.file("a.swift")
        state.setViewed(file, true)
        state.scope = .uncommitted
        #expect(!state.isViewed(file))
        state.setCollapsed(file, true)
        // Pruning the shown scope leaves the other's marks.
        state.prune(keeping: [])
        state.scope = .session
        #expect(state.isViewed(file))
        state.scope = .uncommitted
        #expect(!state.isCollapsed(file))
    }

    @Test func aChosenCommitThatLeftTheListFallsBackToTheSessionAndItsMarksGo() {
        var state = DiffReviewState()
        state.scope = .commit(Self.first.sha)
        let file = Self.file("a.swift")
        state.setViewed(file, true)
        state.keepCommits([Self.first, Self.second])
        #expect(state.scope == .commit(Self.first.sha))
        #expect(state.isViewed(file))
        state.keepCommits([Self.second])
        #expect(state.scope == .session)
        state.scope = .commit(Self.first.sha)
        #expect(!state.isViewed(file))
    }

    @Test func theLiveScopesAndTheChoiceMapToADiffTarget() {
        #expect(DiffScopeChoice.session.target == .live(.session))
        #expect(DiffScopeChoice.uncommitted.target == .live(.uncommitted))
        #expect(DiffScopeChoice.commit(Self.first.sha).target == .commit(Self.first.sha))
    }

    @Test func menuItemsHaveStableIdentifiers() {
        #expect(DiffScopeMenuModel.identifier(for: .session) == "diff-scope-session")
        #expect(DiffScopeMenuModel.identifier(for: .uncommitted) == "diff-scope-uncommitted")
        #expect(DiffScopeMenuModel.identifier(for: .commit(Self.first.sha)) == "diff-scope-commit-aaaaaaa")
    }

    @Test func openInDiffShowsTheFileOnTheSessionScope() {
        var state = DiffReviewState()
        state.scope = .commit(Self.first.sha)
        state.openInDiff("a.swift")
        #expect(state.scope == .session)
        #expect(state.scrollTarget == "a.swift")
    }
}
