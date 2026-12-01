import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Testing
@testable import PercolatorCompanion

/// The scene's Archive and Remove Project questions (#439): which one waits to show, and which drop with what they ask
/// about (as the Mac's `clearHostState`/`projectsChanged` drop its dialogs).
@MainActor @Suite(.timeLimit(.minutes(1))) struct SessionControlPromptsTests {
    static let studio = HostRef.remote("studio")
    static let host = HostID(rawValue: "h")
    static let project = Project(id: ProjectID(host: host, local: "p"), name: "demo", path: "/r/demo", isGitRepository: true)
    static let session = Session(
        id: SessionID(host: host, local: "s"), projectID: project.id, name: "s", workspace: .root, status: .idle, agents: [],
        createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0))

    static func asking() -> SessionControlPrompts {
        let prompts = SessionControlPrompts()
        prompts.runningWork = .init(session: session, host: studio, refusal: nil)
        prompts.uncommitted = .init(session: session, host: studio, refusal: ArchiveRefusal(.uncommittedChanges, session: session))
        prompts.removeProject = .init(confirmation: RemoveProjectConfirmation(project: project, sessions: []), host: studio)
        prompts.kept = RemoveProjectKept(projectName: "demo", worktrees: [KeptWorktree(path: "/w", reason: .dirty)])
        return prompts
    }

    @Test func theyWaitToShowOneAtATimeInOrder() {
        let prompts = Self.asking()
        #expect(prompts.pending == .runningWork)
        prompts.runningWork = nil
        #expect(prompts.pending == .uncommitted)
        prompts.uncommitted = nil
        #expect(prompts.pending == .removeProject)
        prompts.removeProject = nil
        #expect(prompts.pending == .kept)
        prompts.kept = nil
        #expect(prompts.pending == nil)
        #expect(!prompts.isPresenting)
    }

    @Test func whileTheHostIsLiveAndHasThemTheyStay() {
        let prompts = Self.asking()
        prompts.reconcile(shown: Self.studio, sessions: [Self.session.id], projects: [Self.project.id])
        #expect(prompts.pending == .runningWork)
        #expect(prompts.uncommitted != nil && prompts.removeProject != nil && prompts.kept != nil)
    }

    @Test func notConnectedKeepsThemNothingIsKnownGone() {
        let prompts = Self.asking()
        prompts.reconcile(shown: Self.studio, sessions: nil, projects: nil)
        #expect(prompts.runningWork != nil && prompts.uncommitted != nil && prompts.removeProject != nil)
    }

    @Test func aGoneSessionOrProjectDropsItsQuestion() {
        let prompts = Self.asking()
        prompts.reconcile(shown: Self.studio, sessions: [], projects: [Self.project.id])
        #expect(prompts.runningWork == nil && prompts.uncommitted == nil)
        #expect(prompts.removeProject != nil)
        prompts.reconcile(shown: Self.studio, sessions: [], projects: [])
        #expect(prompts.removeProject == nil)
        #expect(prompts.kept != nil, "what was kept is told whatever")
    }

    @Test func anotherHostShownDropsEveryQuestion() {
        let prompts = Self.asking()
        prompts.reconcile(shown: .remote("other"), sessions: [Self.session.id], projects: [Self.project.id])
        #expect(prompts.runningWork == nil && prompts.uncommitted == nil && prompts.removeProject == nil)
        #expect(prompts.kept != nil)
    }
}
