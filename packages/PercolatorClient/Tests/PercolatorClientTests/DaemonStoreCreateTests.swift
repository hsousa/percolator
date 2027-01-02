import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #368: `project.create` from the store.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreCreateTests {
    private func connected(_ link: ScriptedLink) async -> DaemonStore {
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return store
    }

    @Test func theProjectIsListedWithTheAnswer() async throws {
        let space = SpaceID(host: Fixtures.host, local: "side"), project = Fixtures.project()
        let link = ScriptedLink(welcome: Fixtures.welcome()) { _ in .project(project) }
        let store = await connected(link)
        #expect(store.supportsCreate)
        #expect(try await store.createProject(name: "moon", parent: "/h", git: false, space: space) == project)
        #expect(store.projects == [project])
        #expect(link.requests.contains(.projectCreate(ProjectCreateParams(name: "moon", parent: "/h", git: false, space: space))))
        await store.stop()
    }

    @Test func anAnswerOfAnotherKindIsAnError() async {
        let store = await connected(ScriptedLink(welcome: Fixtures.welcome()) { _ in .accepted })
        await #expect(throws: ClientError.self) { try await store.createProject(name: "moon", parent: "/h", git: true) }
        #expect(store.projects.isEmpty)
        await store.stop()
    }
}
