import Foundation
import Testing
import PercolatorProtocol
import PercolatorClient
@testable import PercolatorCore

@Suite(.serialized) struct DaemonIntegrationTests {
    @Test(.timeLimit(.minutes(1)))
    func clientsCreateSessionsAndSeeEachOthersEvents() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(paths: paths, version: "test")
        try await daemon.start()
        defer { daemon.stop() }

        let socketAttributes = try FileManager.default.attributesOfItem(atPath: paths.socket.path)
        #expect((socketAttributes[.posixPermissions] as? Int) == 0o600)

        let (alice, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await alice.close() } }
        #expect(welcome.snapshot.projects.isEmpty)
        #expect(welcome.hostID == daemon.hostID)
        let (bob, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await bob.close() } }
        var bobEvents = bob.events.makeAsyncIterator()

        guard case let .project(project) = try await alice.request(.projectAdd(ProjectAddParams(path: repo.path))) else {
            Issue.record("expected project"); return
        }
        let create = SessionCreateParams(projectID: project.id, name: "Fix Sync", workspace: .newWorktree(branch: nil, baseRef: nil))
        guard case let .session(session) = try await alice.request(.sessionCreate(create)) else {
            Issue.record("expected session"); return
        }
        guard case let .worktree(path, branch, _, owned) = session.workspace else {
            Issue.record("expected worktree"); return
        }
        #expect(branch == "fix-sync")
        #expect(owned)
        #expect(FileManager.default.fileExists(atPath: path))

        #expect(await bobEvents.next()?.event == .projectUpserted(project))
        #expect(await bobEvents.next()?.event == .sessionUpserted(session))

        let failure = try await alice.request(.sessionCreate(SessionCreateParams(projectID: ProjectID(host: daemon.hostID, local: "nope"), name: "x", workspace: .root)))
        guard case let .failure(error) = failure else { Issue.record("expected failure"); return }
        #expect(error.code == .notFound)
    }

    @Test(.timeLimit(.minutes(1)))
    func stateSurvivesDaemonRestart() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let folder = temp.url.appending(path: "notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))

        let first = try await Daemon(paths: paths, version: "test")
        try await first.start()
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        _ = try await client.request(.projectAdd(ProjectAddParams(path: folder.path)))
        await client.close()
        first.stop()

        let second = try await Daemon(paths: paths, version: "test")
        try await second.start()
        defer { second.stop() }
        let (again, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await again.close() } }
        #expect(welcome.snapshot.projects.map(\.name) == ["notes"])
    }

    @Test(.timeLimit(.minutes(1)))
    func secondDaemonOnSameSocketIsRejectedAndFirstKeepsServing() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let first = try await Daemon(paths: paths, version: "test")
        try await first.start()
        defer { first.stop() }

        let second = try await Daemon(paths: paths, version: "test")
        await #expect(throws: DaemonServerError.alreadyRunning(paths.socket.path)) {
            try await second.start()
        }

        let (client, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        #expect(welcome.hostID == first.hostID)
    }

    @Test(.timeLimit(.minutes(1)))
    func stopEndsConnectedClients() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(paths: paths, version: "test")
        try await daemon.start()
        defer { daemon.stop() }

        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        daemon.stop()

        var events = client.events.makeAsyncIterator()
        #expect(await events.next() == nil)
        await #expect(throws: (any Error).self) {
            _ = try await client.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test)))
        }
    }
}
