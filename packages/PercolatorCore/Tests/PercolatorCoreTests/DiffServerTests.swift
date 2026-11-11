import Foundation
import Testing
import PercolatorProtocol
import PercolatorClient
@testable import PercolatorCore

@Suite(.serialized, .timeLimit(.minutes(1))) struct DiffServerTests {
    private struct Rig {
        let temp: TempDir
        let paths: PercolatorPaths
        let daemon: Daemon
        let repo: URL

        static func make() async throws -> Rig {
            let temp = try TempDir()
            let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
            let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
            let home = temp.url.path
            let path = try StubClaude.path(in: temp.url)
            let daemon = try await Daemon(paths: paths, version: "test", environment: { ["PATH": path, "HOME": home] })
            try await daemon.start()
            return Rig(temp: temp, paths: paths, daemon: daemon, repo: repo)
        }

        func session(_ client: DaemonClient, folder: URL? = nil) async throws -> Session {
            guard case let .project(project) = try await client.request(.projectAdd(ProjectAddParams(path: (folder ?? repo).path))),
                  case let .sessionCreated(sessionCreated) = try await client.request(.sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))), case let session = sessionCreated.session else {
                throw ClientError.unexpectedResponse
            }
            return session
        }

        func teardown() async {
            await daemon.stop()
            temp.remove()
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func subscribeAnswersWithTheSummaryAndFileAnswersWithHunks() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.teardown() } }
        let (client, _) = try await DaemonClient.connect(socketPath: rig.paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        let session = try await rig.session(client)
        try GitFixture.write("hello\nthere\n", to: "README.md", in: rig.repo)

        guard case let .diffSummary(summary) = try await client.request(.diffSubscribe(SessionTarget(sessionID: session.id))) else {
            Issue.record("expected diffSummary"); return
        }
        #expect(summary.files.map(\.path) == ["README.md"])

        guard case let .diffFile(file) = try await client.request(.diffFile(DiffFileParams(sessionID: session.id, path: "README.md"))) else {
            Issue.record("expected diffFile"); return
        }
        #expect(file.hunks.count == 1)

        #expect(try await client.request(.diffUnsubscribe(SessionTarget(sessionID: session.id))) == .accepted)
    }

    @Test(.timeLimit(.minutes(1)))
    func aPlainFolderAnswersNotAGitRepoAndAnUnknownFileNotFound() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.teardown() } }
        let folder = rig.temp.url.appending(path: "notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let (client, _) = try await DaemonClient.connect(socketPath: rig.paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        let plain = try await rig.session(client, folder: folder)

        guard case let .failure(error) = try await client.request(.diffSubscribe(SessionTarget(sessionID: plain.id))) else {
            Issue.record("expected failure"); return
        }
        #expect(error.code == .notAGitRepo)

        let session = try await rig.session(client)
        guard case let .failure(missing) = try await client.request(.diffFile(DiffFileParams(sessionID: session.id, path: "Nope.txt"))) else {
            Issue.record("expected failure"); return
        }
        #expect(missing.code == .notFound)
    }

    @Test(.timeLimit(.minutes(1)))
    func unsubscribingOrDisconnectingStopsTheWatch() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.teardown() } }
        let (client, _) = try await DaemonClient.connect(socketPath: rig.paths.socket, clientKind: .test)
        let session = try await rig.session(client)
        let target = SessionTarget(sessionID: session.id)

        guard case .diffSummary = try await client.request(.diffSubscribe(target)) else { Issue.record("expected diffSummary"); return }
        #expect(await rig.daemon.diffs.watchCount() == 1)
        #expect(try await client.request(.diffUnsubscribe(target)) == .accepted)
        #expect(await eventually { await rig.daemon.diffs.watchCount() == 0 })

        guard case .diffSummary = try await client.request(.diffSubscribe(target)) else { Issue.record("expected diffSummary"); return }
        #expect(await rig.daemon.diffs.watchCount() == 1)
        await client.close()
        #expect(await eventually { await rig.daemon.diffs.watchCount() == 0 })
    }
}

private func eventually(timeout: Duration = .seconds(60), _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        do { try await Task.sleep(for: .milliseconds(20)) } catch { break }
    }
    return await condition()
}
