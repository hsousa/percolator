import Foundation
import Testing
import PercolatorProtocol
import PercolatorClient
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct ProjectRemoveDaemonTests {
    @Test(.timeLimit(.minutes(1)))
    func aRemovalOverTheSocketEndsTheDiffStreamAndTheGitWatch() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment, gitStatus: true)
        try await daemon.start()
        defer { await daemon.stop() }
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await client.close() } }

        guard case let .project(project) = try await client.request(.projectAdd(ProjectAddParams(path: repo.path))) else {
            Issue.record("expected project"); return
        }
        let home = try #require(project.homeSessionID)
        let (_, diffs) = try await daemon.diffs.subscribe(home)
        #expect(await TerminalProbe.eventually { await daemon.gitStatus.watchCount() == 1 })

        let response = try await client.request(.projectRemove(ProjectRemoveParams(projectID: project.id, removeWorktrees: false, force: false)))
        #expect(response == .projectRemoved(ProjectRemoval(projectID: project.id, keptWorktrees: [])))
        var iterator = diffs.makeAsyncIterator()
        #expect(await iterator.next() == nil)
        #expect(await daemon.diffs.watchCount() == 0)
        #expect(await daemon.gitStatus.watchCount() == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnknownProjectIsAnsweredNotFound() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await daemon.start()
        defer { await daemon.stop() }
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        let params = ProjectRemoveParams(projectID: ProjectID(host: HostID(rawValue: "x"), local: "nope"), removeWorktrees: false, force: false)
        guard case let .failure(error) = try await client.request(.projectRemove(params)) else { Issue.record("expected a failure"); return }
        #expect(error.code == .notFound)
    }
}
