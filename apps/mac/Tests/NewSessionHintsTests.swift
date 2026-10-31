import Foundation
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@MainActor @Suite struct NewSessionHintsTests {
    typealias Hints = NewSessionHints

    private func query(
        _ name: String = "Fix login", prompt: String = "", choice: Hints.WorkspaceChoice = .projectDefault, branch: String = "",
        base: String? = nil, existing: String? = nil
    ) -> Hints.Query {
        Hints.Query(name: name, prompt: prompt, choice: choice, branch: branch, base: base, existing: existing)
    }

    private let worktree = WorkspacePreview(kind: .worktree, branch: "claude/fix-login", directoryName: "fix-login")
    private let fromPrompt = WorkspacePreview(
        kind: .worktree, branch: "claude/fix-the-login-crash", directoryName: "fix-the-login-crash",
        name: "Fix the login crash", autoNamed: true)

    // MARK: Previews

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

    @Test func anEmptyNameAndPromptKeepTheHintButFallBackOnThePlaceholder() {
        var hints = Hints(isGitRepository: true)
        let q = query()
        hints.begin(q)
        hints.record(worktree, for: q)
        hints.begin(query("  ", prompt: " \n "))
        #expect(hints.workspaceHint == "Creates a new worktree")
        #expect(hints.branchPlaceholder == "Branch (optional)")
    }

    @Test func aPromptAloneNamesTheBranchPlaceholder() {
        var hints = Hints(isGitRepository: true)
        let q = query("", prompt: "Fix the login crash", choice: .newWorktree)
        hints.begin(q)
        hints.record(fromPrompt, for: q)
        #expect(hints.branchPlaceholder == "claude/fix-the-login-crash")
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
        #expect(!query("", prompt: "fix it", choice: .newWorktree, branch: "bad name").isPreviewable)
    }

    @Test func aPromptWithNoNameIsPreviewedForItsPlaceholderName() {
        #expect(query("", prompt: "fix it", choice: .root).isPreviewable)
        #expect(query("", prompt: "fix it", choice: .newWorktree, branch: "mine").isPreviewable)
        #expect(query("", prompt: "fix it", choice: .existingBranch, existing: "feature").isPreviewable)
        // A typed name needs no placeholder name.
        #expect(!query("Mine", prompt: "fix it", choice: .root).isPreviewable)
        // No branch picked yet: nothing to preview; the name falls back to the excerpt.
        #expect(!query("", prompt: "fix it", choice: .existingBranch).isPreviewable)
        #expect(!query("Mine", choice: .existingBranch, existing: "feature").isPreviewable)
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
        for choice in [Hints.WorkspaceChoice.root, .newWorktree, .existingBranch] {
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

    @Test func aPreviewForAnOlderPromptIsDropped() {
        var hints = Hints(isGitRepository: true)
        let old = query("", prompt: "Fix the login", choice: .newWorktree)
        let current = query("", prompt: "Fix the login crash", choice: .newWorktree)
        hints.begin(old)
        hints.begin(current)
        hints.record(WorkspacePreview(kind: .worktree, branch: "claude/fix-the-login", name: "Fix the login", autoNamed: true), for: old)
        #expect(hints.preview == nil)
        #expect(hints.namePlaceholder == "Fix the login crash")
        hints.record(fromPrompt, for: current)
        #expect(hints.namePlaceholder == "Fix the login crash")
        #expect(hints.preview == fromPrompt)
    }

    @Test func theLastResultStaysWhileTheNextIsPending() {
        var hints = Hints(isGitRepository: true)
        hints.begin(query("one"))
        hints.record(worktree, for: query("one"))
        hints.begin(query("one two"))
        #expect(hints.branchPlaceholder == "claude/fix-login")
    }

    // MARK: Name placeholder and captions

    @Test func theNamePlaceholderIsNameWithoutAPrompt() {
        var hints = Hints(isGitRepository: true)
        #expect(hints.namePlaceholder == "Name")
        hints.begin(query(""))
        #expect(hints.namePlaceholder == "Name")
        hints.begin(query("", prompt: "   \n"))
        #expect(hints.namePlaceholder == "Name")
    }

    @Test func theNamePlaceholderIsTheExcerptUntilThePreviewNamesIt() {
        var hints = Hints(isGitRepository: true)
        let prompt = "Fix the login crash when the keychain item is missing on first launch"
        let q = query("", prompt: prompt, choice: .newWorktree)
        hints.begin(q)
        #expect(hints.namePlaceholder == PromptExcerpt.make(prompt))
        hints.record(WorkspacePreview(kind: .worktree, name: "Issue #209", autoNamed: true), for: q)
        #expect(hints.namePlaceholder == "Issue #209")
        // A failed preview falls back to the excerpt.
        hints.record(nil, for: q)
        #expect(hints.namePlaceholder == PromptExcerpt.make(prompt))
    }

    @Test func aPreviewWithoutANameFallsBackToTheExcerpt() {
        var hints = Hints(isGitRepository: true)
        let q = query("", prompt: "Review pairing", choice: .root)
        hints.begin(q)
        hints.record(WorkspacePreview(kind: .root, name: ""), for: q)
        #expect(hints.namePlaceholder == "Review pairing")
    }

    @Test func clearingThePromptDropsThePreviewsName() {
        var hints = Hints(isGitRepository: true)
        let q = query("", prompt: "Review pairing", choice: .newWorktree)
        hints.begin(q)
        hints.record(fromPrompt, for: q)
        hints.begin(query("", choice: .newWorktree))
        #expect(hints.namePlaceholder == "Name")
        #expect(hints.nameHint == nil)
    }

    @Test func theNameHintShowsOnlyWhenTheDaemonWillNameIt() {
        var hints = Hints(isGitRepository: true)
        let q = query("", prompt: "Fix the login crash", choice: .newWorktree)
        hints.begin(q)
        #expect(hints.nameHint == nil)  // no preview yet
        hints.record(fromPrompt, for: q)
        #expect(hints.nameHint == "Named from your prompt in a few seconds. Type a name to keep your own.")
        // Auto-naming off in config.
        hints.record(WorkspacePreview(kind: .worktree, name: "Fix the login crash", autoNamed: false), for: q)
        #expect(hints.nameHint == nil)
        hints.record(WorkspacePreview(kind: .worktree, name: "Fix the login crash"), for: q)
        #expect(hints.nameHint == nil)
    }

    @Test func aTypedNameHidesTheNameHintEvenBeforeTheNextPreview() {
        var hints = Hints(isGitRepository: true)
        let q = query("", prompt: "Fix the login crash", choice: .newWorktree)
        hints.begin(q)
        hints.record(fromPrompt, for: q)
        hints.begin(query("Mine", prompt: "Fix the login crash", choice: .newWorktree))
        #expect(hints.nameHint == nil)
        #expect(hints.branchCaption == nil)
    }

    @Test func theBranchCaptionSaysItIsRenamedFromThePrompt() {
        var hints = Hints(isGitRepository: true)
        let q = query("", prompt: "Fix the login crash", choice: .newWorktree)
        hints.begin(q)
        #expect(hints.branchCaption == nil)
        hints.record(fromPrompt, for: q)
        #expect(hints.branchCaption == "Renamed from your prompt. Folder: fix-the-login-crash")
        hints.record(WorkspacePreview(kind: .worktree, branch: "claude/x", autoNamed: true), for: q)
        #expect(hints.branchCaption == "Renamed from your prompt.")
        hints.record(WorkspacePreview(kind: .worktree, branch: "claude/x", directoryName: "x", autoNamed: false), for: q)
        #expect(hints.branchCaption == nil)
    }

    @Test func theBranchCaptionIsOnlyForANewWorktreeWithNoTypedBranch() {
        var hints = Hints(isGitRepository: true)
        let typed = query("", prompt: "Fix it", choice: .newWorktree, branch: "mine")
        hints.begin(typed)
        hints.record(fromPrompt, for: typed)
        #expect(hints.branchCaption == nil)
        let existing = query("", prompt: "Fix it", choice: .existingBranch, existing: "feature")
        hints.begin(existing)
        hints.record(fromPrompt, for: existing)
        #expect(hints.branchCaption == nil)
    }

    // MARK: Branch rules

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
        #expect(Hints.branchProblem(choice: .existingBranch, branch: "bad name") == nil)
        #expect(Hints.request(choice: .root, branch: "bad name", base: "main", existing: "x") == .root)
        #expect(Hints.request(choice: .projectDefault, branch: "bad name", base: "main", existing: "x") == nil)
    }

    @Test func aBlankBranchIsNotAProblem() {
        #expect(Hints.branchProblem(choice: .newWorktree, branch: "") == nil)
        #expect(Hints.branchProblem(choice: .newWorktree, branch: "   ") == nil)
        #expect(Hints.request(choice: .newWorktree, branch: "   ", base: nil, existing: nil) == .newWorktree(branch: nil, baseRef: nil))
    }

    @Test func theTrimmedBranchIsValidatedAndSent() {
        #expect(Hints.branchProblem(choice: .newWorktree, branch: " feature ") == nil)
        #expect(Hints.request(choice: .newWorktree, branch: " feature ", base: nil, existing: nil) == .newWorktree(branch: "feature", baseRef: nil))
    }

    @Test func aNewWorktreeCarriesTheBase() {
        #expect(Hints.request(choice: .newWorktree, branch: "", base: "main", existing: nil) == .newWorktree(branch: nil, baseRef: "main"))
        #expect(Hints.request(choice: .newWorktree, branch: "x", base: "release/1.0", existing: "y") == .newWorktree(branch: "x", baseRef: "release/1.0"))
    }

    @Test func anExistingBranchIsSentByName() {
        #expect(Hints.request(choice: .existingBranch, branch: "typed", base: "main", existing: "feature/invitations")
            == .existingBranch(name: "feature/invitations"))
        // Nothing picked: no request (Create is disabled then).
        #expect(Hints.request(choice: .existingBranch, branch: "", base: nil, existing: nil) == nil)
    }

    @Test func queriesTrimAndBuildTheRequest() {
        #expect(query(" a ", prompt: " p ", choice: .newWorktree, branch: " b ") == query("a", prompt: "p", choice: .newWorktree, branch: "b"))
        #expect(query().workspace == nil)
        #expect(query(choice: .root).workspace == .root)
        #expect(query(choice: .newWorktree).workspace == .newWorktree(branch: nil, baseRef: nil))
        #expect(query(choice: .newWorktree, branch: "x").workspace == .newWorktree(branch: "x", baseRef: nil))
        #expect(query(choice: .newWorktree, base: "main").workspace == .newWorktree(branch: nil, baseRef: "main"))
        #expect(query(choice: .existingBranch, existing: "f").workspace == .existingBranch(name: "f"))
        #expect(query(prompt: "p").previewPrompt == "p")
        #expect(query(prompt: "  ").previewPrompt == nil)
    }

    // MARK: Prompt

    @Test(arguments: ["/model", "/effort", "/permissions", "/clear", "/terminal"])
    func aBuiltInIsRefused(command: String) {
        let message = "\(command) only works in a running session."
        #expect(Hints.promptProblem(command) == message)
        #expect(Hints.promptProblem("\(command) some args") == message)
        #expect(Hints.promptProblem("\(command)\nmore") == message)
        #expect(Hints.promptProblem(command.uppercased()) == message)
        #expect(!Hints.canCreate(prompt: command, name: "", choice: .root, branch: "", existing: nil, isCreating: false))
        #expect(!Hints.canCreate(prompt: "\(command) x", name: "Typed", choice: .root, branch: "", existing: nil, isCreating: false))
    }

    @Test(arguments: ["/ptr:issue 209", "/usr/bin", "/usr/bin/env", "/review 12", "/clearly", "/models", " /clear", "fix /clear", "", "   ", "/", "/1"])
    func otherTextIsNotRefused(prompt: String) {
        #expect(Hints.promptProblem(prompt) == nil)
    }

    @Test func thePromptIsSentAsTypedOrNotAtAll() {
        #expect(Hints.promptToSend("") == nil)
        #expect(Hints.promptToSend(" \n\t ") == nil)
        #expect(Hints.promptToSend("  Fix it\n") == "  Fix it\n")
        #expect(Hints.promptToSend("/ptr:issue 209") == "/ptr:issue 209")
    }

    // MARK: Create

    @Test func createNeedsAPromptOrAName() {
        #expect(Hints.canCreate(prompt: "Fix it", name: "", choice: .newWorktree, branch: "", existing: nil, isCreating: false))
        #expect(Hints.canCreate(prompt: "", name: "a", choice: .newWorktree, branch: "", existing: nil, isCreating: false))
        #expect(Hints.canCreate(prompt: "Fix it", name: "a", choice: .newWorktree, branch: "", existing: nil, isCreating: false))
        #expect(!Hints.canCreate(prompt: "", name: "", choice: .newWorktree, branch: "", existing: nil, isCreating: false))
        #expect(!Hints.canCreate(prompt: " \n ", name: "  ", choice: .newWorktree, branch: "", existing: nil, isCreating: false))
    }

    @Test func createNeedsNoBadBranchAndNothingInFlight() {
        #expect(Hints.canCreate(prompt: "", name: "a", choice: .newWorktree, branch: "ok", existing: nil, isCreating: false))
        #expect(!Hints.canCreate(prompt: "", name: "a", choice: .newWorktree, branch: "bad name", existing: nil, isCreating: false))
        #expect(!Hints.canCreate(prompt: "Fix it", name: "", choice: .newWorktree, branch: "bad name", existing: nil, isCreating: false))
        // A second ⌘↩ while the first create is in flight does nothing.
        #expect(!Hints.canCreate(prompt: "Fix it", name: "a", choice: .newWorktree, branch: "ok", existing: nil, isCreating: true))
        #expect(Hints.canCreate(prompt: "", name: "a", choice: .root, branch: "bad name", existing: nil, isCreating: false))
    }

    @Test func anExistingBranchMustBePicked() {
        #expect(!Hints.canCreate(prompt: "Fix it", name: "", choice: .existingBranch, branch: "", existing: nil, isCreating: false))
        #expect(Hints.canCreate(prompt: "Fix it", name: "", choice: .existingBranch, branch: "", existing: "feature", isCreating: false))
        // The Branch field isn't shown for an existing branch: what it held doesn't block.
        #expect(Hints.canCreate(prompt: "", name: "a", choice: .existingBranch, branch: "bad name", existing: "feature", isCreating: false))
    }

    // MARK: Branch list

    private let branches = ProjectBranches(branches: [
        BranchInfo(name: "feature/invitations"),
        BranchInfo(name: "main", checkedOutIn: "/Users/me/percolator"),
        BranchInfo(name: "fix-keychain", checkedOutIn: "/Users/me/.percolator/worktrees/percolator/fix-keychain"),
        BranchInfo(name: "release/1.0")
    ], defaultBase: "main")

    @Test func theBaseListStartsWithTheDefaultThenTheLocalBranches() {
        let list = Hints.BranchList.loaded(branches)
        #expect(list.baseChoices == ["main", "feature/invitations", "fix-keychain", "release/1.0"])
        #expect(list.defaultBase == "main")
        let head = Hints.BranchList.loaded(ProjectBranches(branches: branches.branches, defaultBase: "HEAD"))
        #expect(head.baseChoices == ["HEAD", "feature/invitations", "main", "fix-keychain", "release/1.0"])
        #expect(Hints.baseLabel("HEAD") == "HEAD")
        #expect(Hints.baseLabel("main") == "main")
    }

    @Test func aBranchCheckedOutElsewhereIsListedButNotSelectable() {
        let list = Hints.BranchList.loaded(branches)
        #expect(list.existingChoices.map(\.name) == ["feature/invitations", "main", "fix-keychain", "release/1.0"])
        #expect(list.existingChoices.map(\.isSelectable) == [true, false, false, true])
        #expect(list.defaultExisting == "feature/invitations")
        #expect(list.isSelectable("feature/invitations"))
        #expect(!list.isSelectable("main"))
        #expect(!list.isSelectable("fix-keychain"))
        #expect(!list.isSelectable("gone"))
        // The sheet passes a pick only while it is selectable, so a checked-out branch can't be created on.
        let picked = list.isSelectable("main") ? "main" : nil
        #expect(!Hints.canCreate(prompt: "Fix it", name: "", choice: .existingBranch, branch: "", existing: picked, isCreating: false))
        let root = list.existingChoices[1], other = list.existingChoices[2]
        #expect(Hints.existingLabel(root, projectPath: "/Users/me/percolator") == "main — checked out in the project folder")
        #expect(Hints.existingLabel(root, projectPath: "/Users/me/percolator/") == "main — checked out in the project folder")
        #expect(Hints.existingLabel(other, projectPath: "/Users/me/percolator") == "fix-keychain — checked out in fix-keychain")
        #expect(Hints.existingLabel(list.existingChoices[0], projectPath: "/Users/me/percolator") == "feature/invitations")
    }

    @Test func choosingACheckedOutBranchPicksNothing() {
        let list = Hints.BranchList.loaded(branches)
        #expect(list.pick("feature/invitations") == "feature/invitations")
        #expect(list.pick("main") == nil)  // the project folder
        #expect(list.pick("fix-keychain") == nil)  // another worktree
        #expect(list.pick("gone") == nil)
        #expect(Hints.BranchList.failed.pick("feature/invitations") == nil)
        #expect(Hints.existingMenuTitle(nil) == "None")
        #expect(Hints.existingMenuTitle("release/1.0") == "release/1.0")
    }

    @Test func aPickThatIsNoLongerSelectableIsResetWhenTheListLoads() {
        let list = Hints.BranchList.loaded(branches)
        #expect(list.reconciledExisting("release/1.0") == "release/1.0")
        #expect(list.reconciledExisting(nil) == "feature/invitations")
        #expect(list.reconciledExisting("main") == "feature/invitations")  // checked out in the project folder
        #expect(list.reconciledExisting("gone") == "feature/invitations")
        let none = Hints.BranchList.loaded(ProjectBranches(branches: [BranchInfo(name: "main", checkedOutIn: "/p")], defaultBase: "main"))
        #expect(none.reconciledExisting("main") == nil)
        #expect(Hints.BranchList.failed.reconciledExisting("feature/invitations") == nil)
    }

    @Test func everyBranchCheckedOutLeavesNothingToPick() {
        let list = Hints.BranchList.loaded(ProjectBranches(branches: [BranchInfo(name: "main", checkedOutIn: "/p")], defaultBase: "main"))
        #expect(list.defaultExisting == nil)
        #expect(Hints.BranchList.loaded(ProjectBranches(branches: [], defaultBase: "HEAD")).defaultExisting == nil)
    }

    @Test func aFailedBranchListDisablesOnlyTheBranchPickers() {
        let failed = Hints.BranchList.failed
        #expect(!failed.pickersEnabled)
        #expect(failed.error == "Couldn't list branches")
        #expect(failed.baseChoices.isEmpty)
        #expect(failed.existingChoices.isEmpty)
        #expect(failed.defaultBase == nil)
        #expect(failed.defaultExisting == nil)
        // A new worktree still works (the daemon's configured base); an existing branch can't be picked.
        #expect(Hints.canCreate(prompt: "Fix it", name: "", choice: .newWorktree, branch: "", existing: failed.defaultExisting, isCreating: false))
        #expect(Hints.request(choice: .newWorktree, branch: "", base: failed.defaultBase, existing: nil) == .newWorktree(branch: nil, baseRef: nil))
        #expect(!Hints.canCreate(prompt: "Fix it", name: "", choice: .existingBranch, branch: "", existing: failed.defaultExisting, isCreating: false))
        #expect(Hints.BranchList.loaded(branches).error == nil)
        #expect(Hints.BranchList.loaded(branches).pickersEnabled)
        #expect(Hints.BranchList.loading.error == nil)
        #expect(!Hints.BranchList.loading.pickersEnabled)
    }

    @Test func existingBranchIsOfferedOnlyForAGitRepository() {
        #expect(Hints.choices(isGitRepository: true) == [.projectDefault, .root, .newWorktree, .existingBranch])
        #expect(Hints.choices(isGitRepository: false) == [.projectDefault, .root])
    }
}

// MARK: Provider picker (#222)

@MainActor @Suite struct NewSessionProviderTests {
    typealias Hints = NewSessionHints

    private let codex = ProviderID("codex")

    private func info(_ id: ProviderID, available: Bool = true) -> ProviderInfo {
        ProviderInfo(id: id, displayName: id.rawValue.capitalized, available: available)
    }

    private func account(_ id: String, provider: String = "claude") -> Account {
        Account(id: id, provider: provider, label: id, createdAt: Date(timeIntervalSince1970: 0))
    }

    @Test func onlyAvailableProvidersAreOffered() {
        let all = [info(.claude), info(codex, available: false)]
        #expect(Hints.availableProviders(all).map(\.id) == [.claude])
        #expect(Hints.availableProviders([]).isEmpty)
    }

    @Test func initialProviderPrefersAnAvailableProjectDefault() {
        let both = [info(.claude), info(codex)]
        #expect(Hints.initialProvider(projectDefault: codex, available: both) == codex)
        #expect(Hints.initialProvider(projectDefault: nil, available: both) == .claude)
    }

    @Test func initialProviderFallsBackWhenTheProjectDefaultIsUnavailableOrUnlisted() {
        #expect(Hints.initialProvider(projectDefault: codex, available: [info(.claude)]) == .claude)
        #expect(Hints.initialProvider(projectDefault: "ghost", available: [info(.claude), info(codex)]) == .claude)
    }

    @Test func initialProviderIsTheFirstAvailableWithoutClaude() {
        #expect(Hints.initialProvider(projectDefault: nil, available: [info(codex)]) == codex)
        #expect(Hints.initialProvider(projectDefault: "ghost", available: [info(codex)]) == codex)
    }

    @Test func initialProviderWithNothingAvailableIsClaude() {
        #expect(Hints.initialProvider(projectDefault: codex, available: []) == .claude)
    }

    @Test func theProviderIsReseededWhenItLeavesTheListOrTheListArrives() {
        let both = [info(.claude), info(codex)]
        // Still available: kept, whatever the person picked.
        #expect(Hints.reseededProvider(current: codex, projectDefault: nil, previous: both, available: both) == codex)
        // The picked provider went away: the opening choice for what is left.
        #expect(Hints.reseededProvider(current: codex, projectDefault: codex, previous: both, available: [info(.claude)]) == .claude)
        #expect(Hints.reseededProvider(current: .claude, projectDefault: nil, previous: both, available: [info(codex)]) == codex)
        // The providers arrived after the sheet opened (on Claude): the project's default now applies.
        #expect(Hints.reseededProvider(current: .claude, projectDefault: codex, previous: [], available: both) == codex)
        // Nothing listed any more: kept.
        #expect(Hints.reseededProvider(current: codex, projectDefault: nil, previous: both, available: []) == codex)
    }

    @Test func accountsAreFilteredByProvider() {
        let all = [account("a"), account("b", provider: "codex"), account("c")]
        #expect(Hints.accounts(for: .claude, in: all).map(\.id) == ["a", "c"])
        #expect(Hints.accounts(for: codex, in: all).map(\.id) == ["b"])
        #expect(Hints.accounts(for: codex, in: []).isEmpty)
    }

    @Test func theProjectDefaultAccountOfAnotherProviderFallsToThatProvidersGlobalDefault() {
        let all = [account("a"), account("b", provider: "codex"), account("g", provider: "codex")]
        let selection = Hints.accountSelection(provider: codex, projectDefault: "a", globalDefaults: [codex: "g"], accounts: all)
        #expect(selection == "g")
    }

    @Test func theProjectDefaultAccountOfTheProviderWins() {
        let all = [account("b", provider: "codex"), account("g", provider: "codex")]
        let selection = Hints.accountSelection(provider: codex, projectDefault: "b", globalDefaults: [codex: "g"], accounts: all)
        #expect(selection == "b")
    }

    @Test func anExplicitDefaultProjectAccountStaysDefault() {
        let all = [account("g", provider: "codex")]
        let selection = Hints.accountSelection(
            provider: codex, projectDefault: Account.defaultID, globalDefaults: [codex: "g"], accounts: all)
        #expect(selection == nil)
    }

    @Test func aGlobalDefaultMissingFromTheAccountsStartsOnDefault() {
        let all = [account("a")]
        #expect(Hints.accountSelection(provider: codex, projectDefault: nil, globalDefaults: [codex: "gone"], accounts: all) == nil)
        // Another provider's global default never applies.
        #expect(Hints.accountSelection(provider: codex, projectDefault: nil, globalDefaults: [.claude: "a"], accounts: all) == nil)
    }

    @Test func aDanglingProjectDefaultAccountStartsOnDefault() {
        let all = [account("a")]
        #expect(Hints.accountSelection(provider: .claude, projectDefault: "gone", globalDefaults: [.claude: "a"], accounts: all) == nil)
    }

    @Test func noAccountsStartsOnDefault() {
        #expect(Hints.accountSelection(provider: .claude, projectDefault: nil, globalDefaults: [:], accounts: []) == nil)
    }

    @Test func switchingProviderResetsTheSelection() {
        let all = [account("a"), account("ga"), account("b", provider: "codex")]
        let defaults: [ProviderID: AccountID] = [.claude: "ga", codex: "b"]
        let first = Hints.accountSelection(provider: .claude, projectDefault: nil, globalDefaults: defaults, accounts: all)
        let second = Hints.accountSelection(provider: codex, projectDefault: nil, globalDefaults: defaults, accounts: all)
        #expect(first == "ga")
        #expect(second == "b")
    }

    @Test func theAccountPickerIsEvaluatedOnTheProvidersAccounts() {
        let all = [account("a")]
        #expect(Hints.offersAccountChoice(provider: .claude, projectDefault: nil, globalDefaults: [:], accounts: all))
        #expect(!Hints.offersAccountChoice(provider: codex, projectDefault: nil, globalDefaults: [:], accounts: all))
        #expect(!Hints.offersAccountChoice(provider: codex, projectDefault: "a", globalDefaults: [.claude: "a"], accounts: all))
        #expect(Hints.offersAccountChoice(provider: codex, projectDefault: nil, globalDefaults: [codex: "x"], accounts: all))
        #expect(!Hints.offersAccountChoice(provider: .claude, projectDefault: nil, globalDefaults: [:], accounts: []))
    }

    @Test func theProviderIsSentOnlyWhenChosenOrNotClaude() {
        #expect(Hints.providerToSend(.claude, pickerShown: false) == nil)
        #expect(Hints.providerToSend(.claude, pickerShown: true) == .claude)
        #expect(Hints.providerToSend(codex, pickerShown: false) == codex)
    }
}
