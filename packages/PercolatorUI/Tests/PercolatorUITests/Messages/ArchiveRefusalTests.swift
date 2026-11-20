import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct ArchiveRefusalTests {
    private static let host = HostID(rawValue: "h")

    private func session(_ workspace: Workspace) -> Session {
        Session(
            id: SessionID(host: Self.host, local: "s"), projectID: ProjectID(host: Self.host, local: "p"), name: "Fix sync",
            workspace: workspace, status: .idle, agents: [],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
    }

    private var owned: Session { session(.worktree(path: "/w/fix", branch: "fix-sync", baseRef: "HEAD", owned: true)) }

    @Test func uncommittedChangesKeepTheirWording() throws {
        let refusal = try #require(ArchiveRefusal(ProtocolError(code: .workspaceDirty, message: "m"), session: owned))
        #expect(refusal.reason == .uncommittedChanges)
        #expect(refusal.title == "The worktree has uncommitted changes")
        #expect(refusal.message == "Archiving Fix sync would discard them.")
        #expect(refusal.confirmLabel == "Discard Changes and Archive")
    }

    @Test func anUnmergedBranchSaysItsCommitsAndBranchGo() throws {
        let refusal = try #require(ArchiveRefusal(ProtocolError(code: .branchUnmerged, message: "m"), session: owned))
        #expect(refusal.reason == .unmergedBranch)
        #expect(refusal.title == "The branch has commits that aren't merged")
        #expect(refusal.message == "Archiving Fix sync would delete its branch fix-sync, those commits and any uncommitted changes.")
        #expect(!refusal.title.contains("uncommitted"))
        #expect(refusal.confirmLabel == "Archive Anyway")
    }

    @Test func anUnmergedBranchWithoutAKnownNameStillReads() throws {
        let refusal = try #require(ArchiveRefusal(ProtocolError(code: .branchUnmerged, message: "m"), session: session(.root)))
        #expect(refusal.message == "Archiving Fix sync would delete its branch, those commits and any uncommitted changes.")
    }

    @Test func otherErrorsAreNotARefusalToAskAbout() {
        #expect(ArchiveRefusal(ProtocolError(code: .gitFailed, message: "m"), session: owned) == nil)
        #expect(ArchiveRefusal(ProtocolError(code: .sessionBusy, message: "m"), session: owned) == nil)
        // Running work (#836) asks through the Mac's own confirmation, never the dirty-worktree alert.
        #expect(ArchiveRefusal(ProtocolError(code: .workRunning, message: "m"), session: owned) == nil)
        #expect(ErrorMessage.text(for: ProtocolError(code: .workRunning, message: "")) == "Work is still running in the session.")
        #expect(ArchiveRefusal(ClientError.connectionClosed, session: owned) == nil)
    }

    @Test func theAlertFallbackTextNamesTheBranchNotUncommittedChanges() {
        #expect(ErrorMessage.text(for: ProtocolError(code: .branchUnmerged, message: "")) == "The branch has commits that aren't merged.")
        #expect(ErrorMessage.text(for: ProtocolError(code: .workspaceDirty, message: "")) == "The worktree has uncommitted changes.")
    }
}
