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
        defer { await daemon.stop() }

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
        await first.stop()

        let second = try await Daemon(paths: paths, version: "test")
        try await second.start()
        defer { await second.stop() }
        let (again, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await again.close() } }
        #expect(welcome.snapshot.projects.map(\.name) == ["notes"])
    }

    @Test(.timeLimit(.minutes(1)))
    func secondDaemonIsRejectedBeforeTouchingStateAndFirstKeepsServing() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let first = try await Daemon(paths: paths, version: "test")
        try await first.start()
        defer { await first.stop() }

        let before = try stateFingerprint(paths)
        await #expect(throws: DaemonError.alreadyRunning(lockPath: paths.lockFile.path)) {
            _ = try await Daemon(paths: paths, version: "test")
        }
        #expect(try stateFingerprint(paths) == before)

        let (client, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        #expect(welcome.hostID == first.hostID)
    }

    @Test(.timeLimit(.minutes(1)))
    func lockIsReleasedOnStopAndSocketIsReplacedUnconditionally() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let first = try await Daemon(paths: paths, version: "test")
        try await first.start()
        await first.stop()
        // A stale socket file (e.g. after a crash) is simply replaced once the lock is ours.
        try "stale".write(to: paths.socket, atomically: true, encoding: .utf8)
        let second = try await Daemon(paths: paths, version: "test")
        try await second.start()
        defer { await second.stop() }
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        await client.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func startEnforcesPrivateRootPermissions() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let root = temp.url.appending(path: "home", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let daemon = try await Daemon(paths: PercolatorPaths(root: root), version: "test")
        defer { await daemon.stop() }
        let attributes = try FileManager.default.attributesOfItem(atPath: root.path)
        #expect((attributes[.posixPermissions] as? Int) == 0o700)
    }

    @Test(.timeLimit(.minutes(1)))
    func requestsBeforeHelloAreRejected() async throws {
        let (daemon, paths, temp) = try await startedDaemon()
        defer { await daemon.stop(); temp.remove() }
        let raw = try await FramedConnection.connect(unixPath: paths.socket.path)
        defer { raw.cancel() }
        var responses = raw.frames.makeAsyncIterator()

        try await raw.send(Envelope.request(id: 1, .projectAdd(ProjectAddParams(path: "/tmp"))).frame())
        guard case let .response(id, .failure(error)) = try Envelope(frame: try #require(await responses.next())) else {
            Issue.record("expected failure"); return
        }
        #expect(id == 1)
        #expect(error.code == .invalidRequest)
        #expect(error.message == "hello required")

        try await raw.send(Envelope.request(id: 2, .hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test))).frame())
        guard case .response(_, .welcome) = try Envelope(frame: try #require(await responses.next())) else {
            Issue.record("expected welcome"); return
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func malformedRequestGetsInvalidRequestAndConnectionStaysUsable() async throws {
        let (daemon, paths, temp) = try await startedDaemon()
        defer { await daemon.stop(); temp.remove() }
        let raw = try await FramedConnection.connect(unixPath: paths.socket.path)
        defer { raw.cancel() }
        var responses = raw.frames.makeAsyncIterator()

        let bogus = #"{"id":7,"method":"does.not.exist","params":{},"type":"req"}"#
        try await raw.send(Frame(kind: .control, payload: Data(bogus.utf8)))
        guard case let .response(id, .failure(error)) = try Envelope(frame: try #require(await responses.next())) else {
            Issue.record("expected failure"); return
        }
        #expect(id == 7)
        #expect(error.code == .invalidRequest)

        try await raw.send(Envelope.request(id: 8, .hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test))).frame())
        guard case let .response(id: again, .welcome) = try Envelope(frame: try #require(await responses.next())) else {
            Issue.record("expected welcome"); return
        }
        #expect(again == 8)
    }

    private func startedDaemon() async throws -> (Daemon, PercolatorPaths, TempDir) {
        let temp = try TempDir()
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(paths: paths, version: "test")
        try await daemon.start()
        return (daemon, paths, temp)
    }

    /// Modification dates and contents of every regular file under the root except the live socket.
    private func stateFingerprint(_ paths: PercolatorPaths) throws -> [String: [UInt8]] {
        var result: [String: [UInt8]] = [:]
        let enumerator = FileManager.default.enumerator(at: paths.root, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey])
        while let url = enumerator?.nextObject() as? URL {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
            guard values.isRegularFile == true else { continue }
            let stamp = values.contentModificationDate?.timeIntervalSince1970 ?? 0
            result[url.path] = Array(try Data(contentsOf: url)) + Array("\(stamp)".utf8)
        }
        return result
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppingADaemonTwiceIsSafe() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createDirectories()
        let daemon = try await Daemon(paths: paths, version: "test")
        try await daemon.start()
        async let first: Void = daemon.stop()
        async let second: Void = daemon.stop()
        _ = await (first, second)
        await daemon.stop()
        let next = try await Daemon(paths: paths, version: "test")
        await next.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func stopEndsConnectedClients() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(paths: paths, version: "test")
        try await daemon.start()
        defer { await daemon.stop() }

        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        await daemon.stop()

        var events = client.events.makeAsyncIterator()
        #expect(await events.next() == nil)
        await #expect(throws: (any Error).self) {
            _ = try await client.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test)))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func lateJoinerGetsWatermarkAndOnlyNewerEvents() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let folder = temp.url.appending(path: "notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(paths: paths, version: "test")
        try await daemon.start()
        defer { await daemon.stop() }

        let (alice, first) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await alice.close() } }
        #expect(first.seq == 0)
        guard case let .project(project) = try await alice.request(.projectAdd(ProjectAddParams(path: folder.path))) else {
            Issue.record("expected project"); return
        }
        let (bob, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await bob.close() } }
        #expect(welcome.seq == 1)
        #expect(welcome.snapshot.projects == [project])

        var bobEvents = bob.events.makeAsyncIterator()
        guard case let .session(session) = try await alice.request(.sessionCreate(SessionCreateParams(projectID: project.id, name: "s", workspace: .root))) else {
            Issue.record("expected session"); return
        }
        #expect(await bobEvents.next() == SequencedEvent(seq: 2, event: .sessionUpserted(session)))
        guard case .failure(let error) = try await bob.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test))) else {
            Issue.record("expected failure"); return
        }
        #expect(error.code == .invalidRequest)
    }
}
