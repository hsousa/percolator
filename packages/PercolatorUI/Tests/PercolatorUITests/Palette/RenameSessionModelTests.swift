import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1))) struct RenameSessionModelTests {
    private static let host = HostID(rawValue: "h")
    private static let id = SessionID(host: host, local: "s")

    private func session(
        name: String = "Fix login", workspace: Workspace? = nil, status: SessionStatus = .idle
    ) -> Session {
        Session(
            id: Self.id, projectID: ProjectID(host: Self.host, local: "p"), name: name,
            workspace: workspace ?? .worktree(path: "/w", branch: "claude/fix-login", baseRef: "main", owned: true),
            status: status, agents: [],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0))
    }

    private func error(_ code: ProtocolError.Code, _ message: String = "") -> ProtocolError {
        ProtocolError(code: code, message: message)
    }

    // MARK: Params

    @Test func unchangedHasNoParamsAndCannotSave() {
        let model = RenameSessionModel(session: session())
        #expect(model.params == nil)
        #expect(!model.canSave)
    }

    @Test func nameOnlyChangeSendsOnlyTheName() {
        var model = RenameSessionModel(session: session())
        model.name = "Fix the login crash"
        #expect(model.params == SessionRenameParams(sessionID: Self.id, name: "Fix the login crash", branch: nil))
        #expect(model.canSave)
    }

    @Test func branchOnlyChangeSendsOnlyTheBranch() {
        var model = RenameSessionModel(session: session())
        model.branch = "claude/login-crash"
        #expect(model.params == SessionRenameParams(sessionID: Self.id, name: nil, branch: "claude/login-crash"))
    }

    @Test func bothChangedSendsBoth() {
        var model = RenameSessionModel(session: session())
        model.name = "New"
        model.branch = "claude/new"
        #expect(model.params == SessionRenameParams(sessionID: Self.id, name: "New", branch: "claude/new"))
    }

    @Test func theNameIsTrimmedInTheParams() {
        var model = RenameSessionModel(session: session())
        model.name = "  New name \n"
        #expect(model.params?.name == "New name")
    }

    @Test func aNameChangedOnlyBySurroundingWhitespaceIsNoChange() {
        var model = RenameSessionModel(session: session())
        model.name = "  Fix login "
        #expect(model.params == nil)
    }

    @Test func aBlankNameDisablesSave() {
        var model = RenameSessionModel(session: session())
        model.name = "   "
        #expect(model.params == nil)
        #expect(!model.canSave)
    }

    @Test func aBlankNameDisablesSaveEvenWithAValidBranchChange() {
        var model = RenameSessionModel(session: session())
        model.name = ""
        model.branch = "claude/other"
        #expect(!model.canSave)
    }

    // MARK: Branch

    @Test func aWorktreeSessionWithABranchHasTheBranchField() {
        let model = RenameSessionModel(session: session())
        #expect(model.hasBranchField)
        #expect(model.branch == "claude/fix-login")
    }

    @Test func aRootSessionHasNoBranchField() {
        var model = RenameSessionModel(session: session(workspace: .root))
        #expect(!model.hasBranchField)
        model.branch = "ignored"
        #expect(model.branchProblem == nil)
        #expect(model.params == nil)
    }

    @Test func aDetachedWorktreeHasNoBranchField() {
        let detached = Workspace.worktree(path: "/w", branch: nil, baseRef: nil, owned: true)
        var model = RenameSessionModel(session: session(workspace: detached))
        #expect(!model.hasBranchField)
        model.name = "Other"
        #expect(model.params == SessionRenameParams(sessionID: Self.id, name: "Other", branch: nil))
    }

    @Test func anInvalidBranchHasAProblemAndDisablesSave() {
        var model = RenameSessionModel(session: session())
        model.branch = "bad name"
        #expect(model.branchProblem == BranchNameRules.Violation.whitespace.description)
        #expect(!model.canSave)
        #expect(model.params == nil)
    }

    @Test func aClearedBranchIsRefused() {
        var model = RenameSessionModel(session: session())
        model.branch = ""
        #expect(model.branchProblem == BranchNameRules.Violation.empty.description)
        #expect(!model.canSave)
    }

    @Test func theBranchIsTrimmedAndAnUnchangedOneIsNotSent() {
        var model = RenameSessionModel(session: session())
        model.branch = " claude/fix-login "
        #expect(model.params == nil)
        model.branch = " claude/x "
        #expect(model.params?.branch == "claude/x")
    }

    @Test func anUnchangedBranchThatBreaksTheRulesIsNotAProblem() {
        let odd = Workspace.worktree(path: "/w", branch: "odd..name", baseRef: nil, owned: true)
        var model = RenameSessionModel(session: session(workspace: odd))
        #expect(model.branchProblem == nil)
        model.name = "Other"
        #expect(model.params == SessionRenameParams(sessionID: Self.id, name: "Other", branch: nil))
    }

    @Test func theUntouchedBranchHasNoProblem() {
        #expect(RenameSessionModel(session: session()).branchProblem == nil)
    }

    // MARK: Archived

    @Test func anArchivedSessionCannotBeRenamed() {
        #expect(!RenameSessionModel.canRename(session(status: .archived)))
        // The daemon refuses a session whose workspace is missing.
        #expect(!RenameSessionModel.canRename(session(status: .missing)))
        #expect(RenameSessionModel.canRename(session(status: .idle)))
        var workspace = session(status: .idle)
        workspace.layout = SessionLayout(main: [.overview])
        #expect(!RenameSessionModel.canRename(workspace), "a project's workspace has the project's name")
        #expect(RenameSessionModel.canRename(session(status: .running)))
    }

    // MARK: Errors

    @Test func branchExistsMapsToInlineText() {
        #expect(RenameSessionModel.errorText(for: error(.branchExists)) == "A branch with that name already exists.")
    }

    @Test func invalidBranchNameUsesTheDaemonMessageElseTheFixedText() {
        #expect(RenameSessionModel.errorText(for: error(.invalidBranchName, "No spaces")) == "No spaces")
        #expect(RenameSessionModel.errorText(for: error(.invalidBranchName)) == "That isn't a valid branch name.")
    }

    @Test func otherCodesFallBackToUserMessage() {
        #expect(RenameSessionModel.errorText(for: error(.invalidRequest, "x")) == nil)
        #expect(RenameSessionModel.errorText(for: error(.internalError)) == nil)
        #expect(RenameSessionModel.errorText(for: error(.gitFailed)) == nil)
    }

    @Test func aFailureShowsInlineTextAndReEnablesSave() {
        var model = RenameSessionModel(session: session())
        model.name = "New"
        #expect(model.beginSave() != nil)
        #expect(model.isSaving)
        #expect(!model.canSave)
        model.fail(error(.branchExists))
        #expect(model.errorMessage == "A branch with that name already exists.")
        #expect(!model.isSaving)
        #expect(model.canSave)
    }

    @Test func aFailureWithoutInlineTextUsesUserMessage() {
        var model = RenameSessionModel(session: session())
        model.name = "New"
        _ = model.beginSave()
        let failure = error(.gitFailed, "boom")
        model.fail(failure)
        #expect(model.errorMessage == ErrorMessage.text(for: failure))
    }

    @Test func editingClearsTheError() {
        var model = RenameSessionModel(session: session())
        model.name = "New"
        _ = model.beginSave()
        model.fail(error(.branchExists))
        model.name = "Newer"
        #expect(model.errorMessage == nil)
        model.fail(error(.branchExists))
        model.branch = "claude/z"
        #expect(model.errorMessage == nil)
    }

    // MARK: Saving

    @Test func aSecondSaveWhileSavingDoesNothing() {
        var model = RenameSessionModel(session: session())
        model.name = "New"
        #expect(model.beginSave() != nil)
        #expect(model.beginSave() == nil)
    }

    @Test func saveWithNothingToSaveDoesNotStart() {
        var model = RenameSessionModel(session: session())
        #expect(model.beginSave() == nil)
        #expect(!model.isSaving)
    }

    @Test func beginSaveClearsAPreviousError() {
        var model = RenameSessionModel(session: session())
        model.name = "New"
        _ = model.beginSave()
        model.fail(error(.branchExists))
        _ = model.beginSave()
        #expect(model.errorMessage == nil)
    }

    // MARK: The session changing underneath

    @Test func theModelDiffsAgainstTheValuesItWasOpenedWith() {
        // The namer may rename the session while the sheet is open; the model never re-reads it, so the person's
        // intent (what they typed against what they saw) is what is sent.
        var model = RenameSessionModel(session: session(name: "Fix the login"))
        model.name = "Fix the login"
        #expect(model.params == nil)
        model.name = "Mine"
        #expect(model.params?.name == "Mine")
    }
}
