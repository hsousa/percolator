import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct SessionWorkspaceTests {
    private static let host = HostID(rawValue: "t")

    private func project(path: String) -> Project {
        Project(id: ProjectID(host: Self.host, local: "p"), name: "p", path: path, isGitRepository: true)
    }

    private func session(_ workspace: Workspace, in project: Project) -> Session {
        let date = Date(timeIntervalSince1970: 0)
        return Session(
            id: SessionID(host: Self.host, local: "s"), projectID: project.id, name: "s", workspace: workspace, status: .idle,
            agents: [], createdAt: date, lastActivityAt: date
        )
    }

    @Test func rootSessionResolvesToProjectRoot() {
        let project = project(path: "/tmp/repo")
        let url = session(.root, in: project).workspace(in: project)
        #expect(url == URL(fileURLWithPath: "/tmp/repo", isDirectory: true))
        #expect(url.hasDirectoryPath)
    }

    @Test func worktreeSessionResolvesToWorktreePath() {
        let project = project(path: "/tmp/repo")
        let worktree = Workspace.worktree(path: "/tmp/wt/feature", branch: "feature", baseRef: nil, owned: true)
        let url = session(worktree, in: project).workspace(in: project)
        #expect(url == URL(fileURLWithPath: "/tmp/wt/feature", isDirectory: true))
        #expect(url.path != project.path)
    }

    @Test func unownedWorktreeStillResolvesToItsPath() {
        let project = project(path: "/tmp/repo")
        let worktree = Workspace.worktree(path: "/elsewhere/wt", branch: "b", baseRef: "main", owned: false)
        #expect(session(worktree, in: project).workspace(in: project).path == "/elsewhere/wt")
    }
}
