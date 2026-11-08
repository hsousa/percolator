import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStorePreviewTests {
    private func connected(_ welcome: Welcome, _ handler: @escaping @Sendable (Request) -> Response) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: welcome, responder: handler)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    @Test(.timeLimit(.minutes(1)))
    func previewWorkspaceSendsTheRequestAndReturnsTheResultWithoutTouchingState() async throws {
        let project = Fixtures.project()
        let expected = WorkspacePreview(kind: .worktree, branch: "fix-sync-2", directoryName: "fix-sync-2")
        let (store, link) = await connected(Fixtures.welcome(projects: [project])) { request in
            if case .sessionPreviewWorkspace = request { .workspacePreview(expected) } else { .failure(ProtocolError(code: .invalidRequest, message: "unexpected")) }
        }
        let preview = try await store.previewWorkspace(projectID: project.id, name: "Fix Sync", workspace: .newWorktree(branch: nil, baseRef: nil))
        #expect(preview == expected)
        #expect(link.intents == [
            .sessionPreviewWorkspace(SessionPreviewParams(projectID: project.id, name: "Fix Sync", workspace: .newWorktree(branch: nil, baseRef: nil))),
        ])
        #expect(store.sessions.isEmpty)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func previewWorkspaceSurfacesTheDaemonsError() async {
        let project = Fixtures.project()
        let (store, _) = await connected(Fixtures.welcome(projects: [project])) { _ in
            .failure(ProtocolError(code: .notFound, message: "No such project"))
        }
        await #expect(throws: ProtocolError.self) { try await store.previewWorkspace(projectID: project.id, name: "x", workspace: nil) }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func previewWorkspaceRejectsAnUnexpectedResult() async {
        let project = Fixtures.project()
        let (store, _) = await connected(Fixtures.welcome(projects: [project])) { _ in .accepted }
        await #expect(throws: ClientError.self) { try await store.previewWorkspace(projectID: project.id, name: "x", workspace: nil) }
        await store.stop()
    }
}
