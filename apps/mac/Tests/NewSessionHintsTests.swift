import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@MainActor @Suite struct NewSessionHintsTests {
    typealias Hints = NewSessionHints

    private func query(_ name: String = "Fix login", choice: Hints.WorkspaceChoice = .projectDefault, branch: String = "") -> Hints.Query {
        Hints.Query(name: name, choice: choice, branch: branch)
    }

    private let worktree = WorkspacePreview(kind: .worktree, branch: "claude/fix-login", directoryName: "fix-login")

    @Test func aWorktreePreviewSaysSoAndNamesTheBranch() {
        var hints = Hints(isGitRepository: true)
        let q = query()
        hints.begin(q)
        hints.record(worktree, for: q)
        #expect(hints.workspaceHint == "Creates a new worktree")
        #expect(hints.branchPlaceholder == "claude/fix-login")
    }

    @Test func aRootPreviewSaysTheProjectFolder() {
        var hints = Hints(isGitRepository: true)
        let q = query()
        hints.begin(q)
        hints.record(WorkspacePreview(kind: .root), for: q)
        #expect(hints.workspaceHint == "Uses the project folder")
        #expect(hints.branchPlaceholder == "Branch (optional)")
    }

    @Test func aFailedPreviewFallsBackWithoutAHint() {
        var hints = Hints(isGitRepository: true)
        let q = query()
        hints.begin(q)
        hints.record(worktree, for: q)
        hints.record(nil, for: q)
        #expect(hints.workspaceHint == nil)
        #expect(hints.branchPlaceholder == "Branch (optional)")
    }

    @Test func anEmptyNameKeepsTheHintButFallsBackOnThePlaceholder() {
        var hints = Hints(isGitRepository: true)
        let q = query()
        hints.begin(q)
        hints.record(worktree, for: q)
        hints.begin(query("  "))
        #expect(hints.workspaceHint == "Creates a new worktree")
        #expect(hints.branchPlaceholder == "Branch (optional)")
    }

    @Test func openingWithAnEmptyNameRequestsAPreview() {
        #expect(query("").isPreviewable)
        var hints = Hints(isGitRepository: true)
        let q = query("")
        hints.begin(q)
        hints.record(worktree, for: q)
        #expect(hints.workspaceHint == "Creates a new worktree")
        #expect(hints.branchPlaceholder == "Branch (optional)")
    }

    @Test func onlyWhatTheSheetCanShowIsPreviewed() {
        #expect(query(choice: .projectDefault, branch: "x").isPreviewable)
        #expect(query(choice: .newWorktree).isPreviewable)
        #expect(!query(choice: .newWorktree, branch: "x").isPreviewable)
        #expect(!query(choice: .root).isPreviewable)
        // A branch the client already flags is never sent for a preview.
        #expect(Hints.branchProblem(choice: .newWorktree, branch: "bad name") != nil)
        #expect(!query(choice: .newWorktree, branch: "bad name").isPreviewable)
        #expect(!query(choice: .newWorktree, branch: "HEAD").isPreviewable)
    }

    @Test func clearingTheBranchDropsTheEchoedBranch() {
        var hints = Hints(isGitRepository: true)
        let typed = query(choice: .newWorktree, branch: "mine")
        hints.begin(typed)
        hints.record(WorkspacePreview(kind: .worktree, branch: "mine"), for: typed)
        hints.begin(query(choice: .newWorktree))
        #expect(hints.branchPlaceholder == "Branch (optional)")
    }

    @Test func anUnpreviewableQueryClearsTheOldResult() {
        var hints = Hints(isGitRepository: true)
        let q = query()
        hints.begin(q)
        hints.record(worktree, for: q)
        hints.begin(query(choice: .root))
        #expect(hints.workspaceHint == nil)
        hints.begin(query(choice: .newWorktree))
        #expect(hints.branchPlaceholder == "Branch (optional)")
    }

    @Test func aNonGitProjectAlwaysUsesTheFolder() {
        var hints = Hints(isGitRepository: false)
        #expect(hints.workspaceHint == "Uses the project folder")
        hints.begin(query())
        #expect(hints.workspaceHint == "Uses the project folder")
        hints.record(nil, for: query())
        #expect(hints.workspaceHint == "Uses the project folder")
        #expect(hints.branchPlaceholder == "Branch (optional)")
    }

    @Test func onlyProjectDefaultShowsTheHint() {
        var hints = Hints(isGitRepository: true)
        for choice in [Hints.WorkspaceChoice.root, .newWorktree] {
            let q = query(choice: choice)
            hints.begin(q)
            hints.record(worktree, for: q)
            #expect(hints.workspaceHint == nil)
        }
    }

    @Test func aSlowerEarlierResultCannotOverwriteALaterOne() {
        var hints = Hints(isGitRepository: true)
        let first = query("one"), second = query("two")
        hints.begin(first)
        hints.begin(second)
        hints.record(WorkspacePreview(kind: .worktree, branch: "claude/two"), for: second)
        hints.record(WorkspacePreview(kind: .worktree, branch: "claude/one"), for: first)
        #expect(hints.branchPlaceholder == "claude/two")
        // A stale failure doesn't blank it either.
        hints.record(nil, for: first)
        #expect(hints.branchPlaceholder == "claude/two")
    }

    @Test func theLastResultStaysWhileTheNextIsPending() {
        var hints = Hints(isGitRepository: true)
        hints.begin(query("one"))
        hints.record(worktree, for: query("one"))
        hints.begin(query("one two"))
        #expect(hints.branchPlaceholder == "claude/fix-login")
    }

    @Test(arguments: [
        ("feature/login", false), ("good-name", false), ("bad name", true), ("-x", true), ("a..b", true),
        ("a~b", true), ("x.lock", true), ("/a", true), ("a/", true), ("@", true), ("a.", true)
    ])
    func branchProblemFollowsTheRules(branch: String, invalid: Bool) {
        let problem = Hints.branchProblem(choice: .newWorktree, branch: branch)
        #expect((problem != nil) == invalid)
        if invalid { #expect(problem == BranchNameRules.violation(branch)?.description) }
    }

    @Test func theBranchIsIgnoredUnlessItIsANewWorktree() {
        #expect(Hints.branchProblem(choice: .projectDefault, branch: "bad name") == nil)
        #expect(Hints.branchProblem(choice: .root, branch: "bad name") == nil)
        #expect(Hints.request(choice: .root, branch: "bad name") == .root)
        #expect(Hints.request(choice: .projectDefault, branch: "bad name") == nil)
    }

    @Test func aBlankBranchIsNotAProblem() {
        #expect(Hints.branchProblem(choice: .newWorktree, branch: "") == nil)
        #expect(Hints.branchProblem(choice: .newWorktree, branch: "   ") == nil)
        #expect(Hints.request(choice: .newWorktree, branch: "   ") == .newWorktree(branch: nil, baseRef: nil))
    }

    @Test func theTrimmedBranchIsValidatedAndSent() {
        #expect(Hints.branchProblem(choice: .newWorktree, branch: " feature ") == nil)
        #expect(Hints.request(choice: .newWorktree, branch: " feature ") == .newWorktree(branch: "feature", baseRef: nil))
    }

    @Test func createNeedsANameNoBadBranchAndNothingInFlight() {
        #expect(Hints.canCreate(name: "a", choice: .newWorktree, branch: "ok", isCreating: false))
        #expect(Hints.canCreate(name: "a", choice: .newWorktree, branch: "", isCreating: false))
        #expect(!Hints.canCreate(name: "  ", choice: .newWorktree, branch: "ok", isCreating: false))
        #expect(!Hints.canCreate(name: "a", choice: .newWorktree, branch: "bad name", isCreating: false))
        #expect(!Hints.canCreate(name: "a", choice: .newWorktree, branch: "ok", isCreating: true))
        #expect(Hints.canCreate(name: "a", choice: .root, branch: "bad name", isCreating: false))
    }

    @Test func queriesTrimAndBuildTheRequest() {
        #expect(query(" a ", choice: .newWorktree, branch: " b ") == query("a", choice: .newWorktree, branch: "b"))
        #expect(query().workspace == nil)
        #expect(query(choice: .root).workspace == .root)
        #expect(query(choice: .newWorktree).workspace == .newWorktree(branch: nil, baseRef: nil))
        #expect(query(choice: .newWorktree, branch: "x").workspace == .newWorktree(branch: "x", baseRef: nil))
    }
}
