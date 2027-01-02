import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #1727: the repositories in a folder, and adding several projects.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreAddProjectsTests {
    private func connected(_ link: ScriptedLink) async -> DaemonStore {
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return store
    }

    @Test func repositoriesAreAskedFor() async throws {
        let found = HostRepositories(path: "/h/shop", names: ["api"])
        let link = ScriptedLink(welcome: Fixtures.welcome()) { _ in .hostRepositories(found) }
        let store = await connected(link)
        #expect(store.supportsRepositories)
        #expect(try await store.repositories(in: "/h/shop", opened: "/h") == found)
        #expect(link.requests.contains(.hostRepositories(HostRepositoriesParams(path: "/h/shop", opened: "/h"))))
        await store.stop()
    }

    @Test func anAnswerOfAnotherKindIsAnError() async {
        let store = await connected(ScriptedLink(welcome: Fixtures.welcome()) { _ in .accepted })
        await #expect(throws: ClientError.self) { try await store.repositories(in: "/h", opened: nil) }
        await store.stop()
    }

    @Test func usedRepositoriesAreAskedFor() async throws {
        let found = HostUsedRepositories(home: "/h", repositories: [UsedRepository(path: "/h/app", uses: [])], unchecked: true)
        let link = ScriptedLink(welcome: Fixtures.welcome()) { _ in .hostUsedRepositories(found) }
        let store = await connected(link)
        #expect(store.supportsUsedRepositories)
        #expect(try await store.usedRepositories(includesGuarded: true) == found)
        #expect(link.requests.contains(.hostUsedRepositories(HostUsedRepositoriesParams(includesGuarded: true))))
        await store.stop()
        let other = await connected(ScriptedLink(welcome: Fixtures.welcome()) { _ in .accepted })
        await #expect(throws: ClientError.self) { try await other.usedRepositories(includesGuarded: false) }
        await other.stop()
    }

    @Test func oneRefusedStopsNoneOfTheOthers() async {
        let space = SpaceID(host: Fixtures.host, local: "side")
        func project(_ path: String) -> Project { Project(id: ProjectID(host: Fixtures.host, local: path), name: path, path: path, isGitRepository: true) }
        let link = ScriptedLink(welcome: Fixtures.welcome()) { request in
            guard case .projectAdd(let params) = request else { return .accepted }
            if params.path == "/b" { return .failure(ProtocolError(code: .invalidRequest, message: "no")) }
            return .project(Project(id: ProjectID(host: Fixtures.host, local: params.path), name: params.path, path: params.path, isGitRepository: true))
        }
        let store = await connected(link)
        let added = await store.addProjects(paths: ["/a", "/b", "/c"], space: space)
        #expect(added.projects == [project("/a"), project("/c")])
        #expect(added.failures.map(\.path) == ["/b"])
        #expect((added.failures.first?.error as? ProtocolError)?.message == "no")
        #expect(Set(store.projects.map(\.path)) == ["/a", "/c"])
        let asked = link.requests.filter { if case .projectAdd = $0 { true } else { false } }
        #expect(asked == ["/a", "/b", "/c"].map { .projectAdd(ProjectAddParams(path: $0, space: space)) })
        await store.stop()
    }
}
