import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// `NewSessionRules` (#866; the prompt rules came from the New Session sheet, #209).
@MainActor @Suite(.timeLimit(.minutes(1))) struct NewSessionRulesTests {
    typealias Rules = NewSessionRules

    @Test(arguments: ["/model", "/effort", "/permissions", "/clear", "/terminal", "/archive", "/rename", "/diff", "/fork"])
    func aBuiltInIsRefused(command: String) {
        let message = "\(command) only works in a running session."
        #expect(Rules.promptProblem(command) == message)
        #expect(Rules.promptProblem("\(command) some args") == message)
        #expect(Rules.promptProblem("\(command)\nmore") == message)
        #expect(Rules.promptProblem(command.uppercased()) == message)
    }

    @Test(arguments: ["/ptr:issue 209", "/usr/bin", "/review 12", "/clearly", "/models", " /clear", "fix /clear", "", "   ", "/", "/1"])
    func otherTextIsNotRefused(prompt: String) {
        #expect(Rules.promptProblem(prompt) == nil)
    }

    @Test func thePromptIsSentAsTypedOrNotAtAll() {
        #expect(Rules.promptToSend("") == nil)
        #expect(Rules.promptToSend(" \n\t ") == nil)
        #expect(Rules.promptToSend("  Fix it\n") == "  Fix it\n")
    }

    @Test func theProviderIsSentOnlyWhenChosenOrNotClaude() {
        #expect(Rules.providerToSend(.claude, choiceOffered: false) == nil)
        #expect(Rules.providerToSend(.claude, choiceOffered: true) == .claude)
        #expect(Rules.providerToSend(.codex, choiceOffered: false) == .codex)
    }

    @Test func onlyPicksAreSent() {
        #expect(Rules.settingsToSend(AgentSettings()) == nil)
        #expect(Rules.settingsToSend(AgentSettings(effort: "high")) == AgentSettings(effort: "high"))
    }

    @Test func eachWorkspaceSendsItsRequest() {
        #expect(Rules.Workspace.projectDefault.request == nil)
        #expect(Rules.Workspace.root.request == .root)
        #expect(Rules.Workspace.newWorktree(base: nil).request == .newWorktree(branch: nil, baseRef: nil))
        #expect(Rules.Workspace.newWorktree(base: "main").request == .newWorktree(branch: nil, baseRef: "main"))
        #expect(Rules.Workspace.existingBranch("f").request == .existingBranch(name: "f"))
    }

    @Test func theProjectDefaultSaysWhatItIs() {
        #expect(Rules.title(.projectDefault, defaultWorkspace: .worktree, isGitRepository: true) == "New worktree (default)")
        #expect(Rules.title(.projectDefault, defaultWorkspace: .root, isGitRepository: true) == "Project folder (default)")
        #expect(Rules.title(.projectDefault, defaultWorkspace: nil, isGitRepository: true) == "Project default")
        #expect(Rules.title(.projectDefault, defaultWorkspace: .worktree, isGitRepository: false) == "Project folder")
        #expect(Rules.title(.newWorktree(base: nil), defaultWorkspace: nil, isGitRepository: true) == "New worktree")
        #expect(Rules.title(.existingBranch("x"), defaultWorkspace: nil, isGitRepository: true) == "Branch x")
    }

    private let branches = ProjectBranches(branches: [
        BranchInfo(name: "feature/invitations"),
        BranchInfo(name: "main", checkedOutIn: "/Users/me/percolator"),
        BranchInfo(name: "fix-keychain", checkedOutIn: "/Users/me/.percolator/worktrees/percolator/wt-03"),
    ], defaultBase: "main")

    @Test func theBaseListStartsWithTheDefaultThenTheLocalBranches() {
        let list = Rules.BranchList.loaded(branches)
        #expect(list.baseChoices == ["main", "feature/invitations", "fix-keychain"])
        #expect(list.defaultBase == "main")
        #expect(Rules.BranchList.loaded(ProjectBranches(branches: branches.branches, defaultBase: "HEAD")).baseChoices.first == "HEAD")
    }

    @Test func aBranchCheckedOutElsewhereIsListedButNotSelectable() {
        let list = Rules.BranchList.loaded(branches)
        #expect(list.existingChoices.map(\.isSelectable) == [true, false, false])
        #expect(list.isSelectable("feature/invitations"))
        #expect(!list.isSelectable("main") && !list.isSelectable("gone"))
        let entries = list.existingChoices
        #expect(Rules.checkedOutText(entries[1], projectPath: "/Users/me/percolator/") == "Checked out in the project folder")
        #expect(Rules.checkedOutText(entries[2], projectPath: "/Users/me/percolator") == "Checked out in wt-03")
        #expect(Rules.checkedOutText(entries[0], projectPath: "/Users/me/percolator") == nil)
    }

    @Test func aFailedOrLoadingListOffersNoBranches() {
        #expect(Rules.BranchList.failed.error == "Couldn't list branches")
        #expect(Rules.BranchList.failed.baseChoices.isEmpty && Rules.BranchList.failed.defaultBase == nil)
        #expect(Rules.BranchList.loading.error == nil && Rules.BranchList.loading.existingChoices.isEmpty)
        #expect(Rules.BranchList.loaded(branches).error == nil)
    }

    @Test func everySourceHasItsHoverText() {
        #expect(Rules.sourceText(.model, nil) == nil)
        #expect(Rules.sourceText(.model, .picked) == "Model picked here")
        #expect(Rules.sourceText(.effort, .project) == "Effort from the project's settings")
        #expect(Rules.sourceText(.permissionMode, .inherited(.globalConfig)) == "Mode from the global config")
        #expect(Rules.sourceText(.model, .inherited(.host)) == "Model from this host's default")
        #expect(Rules.sourceText(.model, .inherited(.cli)) == "Model the CLI starts with")
    }
}
