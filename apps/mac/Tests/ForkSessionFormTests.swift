import Foundation
import PercolatorProtocol
import PercolatorUI
import Testing
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct ForkSessionFormTests {
    static let host = HostID(rawValue: "h")
    static let session = Session(
        id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "main", workspace: .root,
        status: .idle, agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
    )

    @Test func aRequestNamesTheReplyAndDefaultsTheName() throws {
        let agent = AgentID(host: Self.host, local: "a")
        let target = MessageTarget(rowID: "msg_1#0", kind: .reply, text: "t", isStreaming: false, messageID: "msg_1", forkable: true)
        let request = try #require(ForkRequest(session: Self.session, agentID: agent, target: target))
        #expect(request.messageID == "msg_1" && request.defaultName == "main fork")
        #expect(request.sessionID == Self.session.id && request.agentID == agent && request.projectID == Self.session.projectID)
        var noID = target
        noID.messageID = nil
        #expect(ForkRequest(session: Self.session, agentID: agent, target: noID) == nil)
        noID.messageID = ""
        #expect(ForkRequest(session: Self.session, agentID: agent, target: noID) == nil)
    }

    @Test func sameWorkspaceNeedsOnlyAName() {
        var form = ForkSessionForm(defaultName: "main fork", isGitRepository: true)
        #expect(form.workspace == .same && form.canFork)
        form.name = "   "
        #expect(!form.canFork)
        form.name = " x "
        #expect(form.trimmedName == "x" && form.canFork)
        form.isForking = true
        #expect(!form.canFork)
    }

    @Test func aNonGitProjectOffersOnlyTheSameWorkspace() {
        #expect(ForkSessionForm(defaultName: "n", isGitRepository: false).choices == [.same])
        #expect(ForkSessionForm(defaultName: "n", isGitRepository: true).choices == [.same, .newWorktree])
    }

    @Test func aNewWorktreeUsesTheTypedBranchElseThePlaceholder() {
        var form = ForkSessionForm(defaultName: "main fork", isGitRepository: true)
        form.choice = .newWorktree
        #expect(form.workspace == nil && !form.canFork) // no placeholder yet, nothing typed
        form.setBranchPlaceholder("claude/main-fork", forName: "main fork")
        #expect(form.workspace == .newWorktree(branch: "claude/main-fork") && form.canFork)
        form.branch = "  mine "
        #expect(form.workspace == .newWorktree(branch: "mine"))
    }

    @Test func aPlaceholderForAnEarlierNameIsNeverSent() {
        // ⌘↩ inside the debounce after editing the name: the old name's branch must not go out.
        var form = ForkSessionForm(defaultName: "main fork", isGitRepository: true)
        form.choice = .newWorktree
        form.setBranchPlaceholder("claude/main-fork", forName: "main fork")
        form.name = "other"
        #expect(form.branchPlaceholder == "" && form.workspace == nil && !form.canFork)
        form.setBranchPlaceholder("claude/other", forName: "  other ")
        #expect(form.workspace == .newWorktree(branch: "claude/other"))
        form.name = "main fork"
        #expect(form.branchPlaceholder == "")
    }

    @Test func aRemovedSourceWorktreeHasItsOwnForkText() {
        var form = ForkSessionForm(defaultName: "main fork", isGitRepository: true)
        form.failed(ProtocolError(code: .worktreeMissing, message: "work's worktree was removed"))
        #expect(form.errorMessage == "This session's worktree was removed, so it can't be forked.")
    }

    @Test func badOrExistingBranchesShowInlineAndBlockForking() {
        var form = ForkSessionForm(defaultName: "main fork", isGitRepository: true)
        form.choice = .newWorktree
        form.branch = "bad..name"
        #expect(form.branchProblem != nil && !form.canFork)
        form.branch = "taken"
        form.existingBranches = ["taken"]
        #expect(form.branchProblem == "A branch named taken already exists." && !form.canFork)
        form.branch = ""
        form.setBranchPlaceholder("taken", forName: "main fork")
        #expect(form.branchProblem == "A branch named taken already exists.")
        form.choice = .same
        #expect(form.branchProblem == nil && form.canFork)
    }

    @Test func theSameWorkspaceIgnoresAnyBranch() {
        var form = ForkSessionForm(defaultName: "main fork", isGitRepository: true)
        form.choice = .newWorktree
        form.branch = "bad..name"
        form.choice = .same
        #expect(form.branchToSend == nil && form.workspace == .same && form.canFork)
    }

    @Test func paramsCarryTheRequestTheNameAndTheWorkspace() throws {
        let agent = AgentID(host: Self.host, local: "a")
        let target = MessageTarget(rowID: "msg_1#0", kind: .reply, text: "t", isStreaming: false, messageID: "msg_1", forkable: true)
        let request = try #require(ForkRequest(session: Self.session, agentID: agent, target: target))
        var form = ForkSessionForm(defaultName: request.defaultName, isGitRepository: true)
        form.name = " other "
        #expect(form.params(for: request) == SessionForkParams(
            sessionID: Self.session.id, agentID: agent, messageID: "msg_1", workspace: .same, name: "other"))
        form.choice = .newWorktree
        form.branch = "feature/x"
        #expect(form.params(for: request) == SessionForkParams(
            sessionID: Self.session.id, agentID: agent, messageID: "msg_1", workspace: .newWorktree(branch: "feature/x"), name: "other"))
        form.branch = "bad..name"
        #expect(form.params(for: request) == nil)
    }

    @Test func aRefusalShowsInlineAndLetsTheUserTryAgain() {
        var form = ForkSessionForm(defaultName: "main fork", isGitRepository: true)
        form.choice = .newWorktree
        form.branch = "late"
        form.isForking = true
        form.failed(ProtocolError(code: .branchExists, message: ""))
        #expect(form.errorMessage == "A branch with that name already exists.")
        #expect(!form.isForking && form.canFork)
        form.failed(ProtocolError(code: .forkPointNotFound, message: ""))
        #expect(form.errorMessage == ErrorMessage.text(for: ProtocolError(code: .forkPointNotFound, message: "")))
    }
}
