import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorCore

@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct DaemonStoreIntegrationTests {
    @Test(.timeLimit(.minutes(1)))
    func theStoreMirrorsARealDaemonAndResyncsAfterItRestarts() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let first = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await first.start()

        let store = DaemonStore(connector: SocketConnector(socket: paths.socket, clientKind: .test), backoff: Backoff(initial: .milliseconds(20), maximum: .milliseconds(100)))
        defer { await store.stop() }
        store.start()
        await waitUntil { if case .connected = store.connection { true } else { false } }

        let project = try await store.addProject(path: repo.path)
        let session = try await store.createSession(projectID: project.id, name: "main", workspace: .root).session
        await waitUntil { store.session(session.id) != nil }
        _ = try await store.applyLayout(.openTab(.diff, in: .main, at: nil), to: session.id)
        await waitUntil { store.session(session.id)?.layout?.main.last == .diff }

        await first.stop()
        await waitUntil { if case .reconnecting = store.connection { true } else { false } }
        #expect(store.session(session.id) != nil) // stale state stays visible

        let second = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await second.start()
        defer { await second.stop() }
        await waitUntil { if case .connected = store.connection { true } else { false } }
        #expect(store.session(session.id)?.layout?.main.last == .diff)
        #expect(store.projects.map(\.id) == [project.id])
    }

    /// A clone goes from the client to a project in the client's list, over the wire (#1726).
    @Test(.timeLimit(.minutes(1)))
    func aCloneBecomesAProjectOfTheStore() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        _ = try await GitFixture.makeRepository(in: temp.url, name: "other.git")
        let config = temp.url.appending(path: "gitconfig")
        try "[url \"file://\(temp.url.path)/\"]\n\tinsteadOf = https://git.test/acme/\n".write(to: config, atomically: true, encoding: .utf8)
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment, cloneGitConfig: config)
        try await daemon.start()
        defer { await daemon.stop() }
        let store = DaemonStore(connector: SocketConnector(socket: paths.socket, clientKind: .test))
        defer { await store.stop() }
        store.start()
        await waitUntil { if case .connected = store.connection { true } else { false } }

        let clone = try await store.cloneProject(url: "https://git.test/acme/other.git", parent: temp.url.appending(path: "Code").path)
        var ended: ProjectClone?
        store.followClone(clone.id) { ended = $0 }
        await waitUntil { ended != nil }
        #expect(ended?.phase == .finished)
        #expect(store.projects.map(\.id) == [ended?.projectID].compactMap { $0 })
        #expect(store.projects.count == 1)
    }
    /// A project goes from the client to the daemon's disk and back (#368).
    @Test(.timeLimit(.minutes(1)))
    func aProjectIsCreatedThroughTheStore() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let config = temp.url.appending(path: "gitconfig")
        try Data().write(to: config)
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment, cloneGitConfig: config)
        try await daemon.start()
        defer { await daemon.stop() }
        let store = DaemonStore(connector: SocketConnector(socket: paths.socket, clientKind: .test))
        defer { await store.stop() }
        store.start()
        await waitUntil { if case .connected = store.connection { true } else { false } }

        let parent = temp.url.appending(path: "Code").path
        let error = await #expect(throws: ProtocolError.self) { try await store.createProject(name: "moon", parent: parent, git: true) }
        #expect(error?.code == .gitIdentityMissing && !FileManager.default.fileExists(atPath: parent))
        try "[user]\n\tname = Ada\n\temail = ada@example.com\n".write(to: config, atomically: true, encoding: .utf8)
        let project = try await store.createProject(name: "moon", parent: parent, git: true)
        #expect(project.isGitRepository && store.projects.map(\.id) == [project.id])
    }
}
