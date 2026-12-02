import Foundation
import Testing
import PercolatorProtocol
import PercolatorClient
@testable import PercolatorCore

/// `files.subscribe` through a real daemon: Diff and Files share its watches, a disconnect releases them, `stop` ends them.
@Suite(.serialized, .timeLimit(.minutes(1))) struct FilesDaemonTests {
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
                  case let .sessionCreated(created) = try await client.request(
                      .sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))
                  ) else {
                throw ClientError.unexpectedResponse
            }
            return created.session
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func diffAndFilesFollowTheSameSessionAndADisconnectReleasesBoth() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        let (client, _) = try await DaemonClient.connect(socketPath: rig.paths.socket, clientKind: .test)
        let session = try await rig.session(client)

        #expect(try await client.request(.filesSubscribe(SessionTarget(sessionID: session.id))) == .accepted)
        guard case .diffSummary = try await client.request(.diffSubscribe(DiffSubscribeParams(sessionID: session.id))) else {
            Issue.record("expected diffSummary"); return
        }
        #expect(await rig.daemon.files.watchCount() == 1)
        #expect(await rig.daemon.diffs.watchCount() == 1)

        await client.close()
        #expect(await pollUntil { await rig.daemon.files.watchCount() == 0 })
        #expect(await pollUntil { await rig.daemon.diffs.watchCount() == 0 })
        await rig.daemon.stop()
    }

    /// Real FSEvents, project added through a symlinked path: events (canonical) still map to the workspace root.
    @Test(.timeLimit(.minutes(1)))
    func aFileWrittenAtTheRootOfASymlinkedProjectIsPushed() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        let link = rig.temp.url.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: rig.temp.url)
        let (client, _) = try await DaemonClient.connect(socketPath: rig.paths.socket, clientKind: .test)
        let session = try await rig.session(client, folder: link.appending(path: "snout"))
        var envelopes = try await EnvelopeClient.connect(to: rig.paths.socket)
        defer { envelopes.connection.cancel() }

        try await envelopes.send(1, .filesSubscribe(SessionTarget(sessionID: session.id)))
        var accepted = false
        while !accepted, let next = try await envelopes.next() {
            if case .response(1, let response) = next {
                #expect(response == .accepted)
                accepted = true
            }
        }
        // The stream starts asynchronously: keep writing until a batch arrives (cancelled below; never a fixed pause, #188).
        let target = rig.repo.appending(path: "seen.txt")
        let writer = Task {
            var attempt = 0
            while !Task.isCancelled {
                try? "x\(attempt)".write(to: target, atomically: false, encoding: .utf8)
                attempt += 1
                do { try await Task.sleep(for: .milliseconds(100)) } catch { break }
            }
        }
        defer { writer.cancel() }
        // A young stream's first batches are rescans (`overflow`, #659): wait for one naming the folder.
        var change: FilesChanged?
        while change == nil, let next = try await envelopes.next() {
            if case .filesChanged(let pushed) = next, pushed.overflow != true { change = pushed }
        }
        #expect(change?.sessionID == session.id)
        #expect(change?.dirs.contains("") == true)
        #expect(change?.overflow == nil)
        await client.close()
        await rig.daemon.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aPlainFolderIsFollowedAndUnknownSessionsAreNotFound() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        let folder = rig.temp.url.appending(path: "notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let (client, _) = try await DaemonClient.connect(socketPath: rig.paths.socket, clientKind: .test)
        let plain = try await rig.session(client, folder: folder)

        // Unlike Diff, Files works without git.
        #expect(try await client.request(.filesSubscribe(SessionTarget(sessionID: plain.id))) == .accepted)
        guard case let .failure(error) = try await client.request(
            .filesSubscribe(SessionTarget(sessionID: SessionID(host: plain.id.host, local: "ghost")))
        ) else {
            Issue.record("expected failure"); return
        }
        #expect(error.code == .notFound)
        #expect(await rig.daemon.files.watchCount() == 1)
        #expect(try await client.request(.filesUnsubscribe(SessionTarget(sessionID: plain.id))) == .accepted)
        #expect(await pollUntil { await rig.daemon.files.watchCount() == 0 })

        // Shutdown ends a live subscription's watch.
        #expect(try await client.request(.filesSubscribe(SessionTarget(sessionID: plain.id))) == .accepted)
        await rig.daemon.stop()
        #expect(await rig.daemon.files.watchCount() == 0)
        await client.close()
    }
}
