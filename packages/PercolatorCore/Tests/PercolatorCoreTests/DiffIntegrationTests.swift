import Foundation
import Testing
import PercolatorProtocol
import PercolatorClient
@testable import PercolatorCore

@Suite(.serialized, .timeLimit(.minutes(1))) struct DiffIntegrationTests {
    @Test(.timeLimit(.minutes(1)))
    func aFileChangedOnDiskIsPushedToASubscribedClient() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let home = temp.url.path
        let path = try StubClaude.path(in: temp.url)
        let daemon = try await Daemon(paths: paths, version: "test", environment: { ["PATH": path, "HOME": home] })
        try await daemon.start()
        defer { Task { await daemon.stop() } }
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        guard case let .project(project) = try await client.request(.projectAdd(ProjectAddParams(path: repo.path))),
              case let .sessionCreated(sessionCreated) = try await client.request(.sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))), case let session = sessionCreated.session else {
            Issue.record("setup failed"); return
        }

        let (summary, events) = try await client.subscribe(diff: session.id)
        #expect(summary.files.isEmpty)
        // The watcher's stream starts asynchronously and misses changes made before it runs, so a single write after a fixed
        // pause is lost when the start is slow, and a busy machine delivers late (#188): rewrite until an update is pushed.
        let writer = Task {
            var attempt = 0
            while !Task.isCancelled {
                try GitFixture.write("changed \(attempt)\n", to: "README.md", in: repo)
                attempt += 1
                try await Task.sleep(for: .milliseconds(200))
            }
        }
        var iterator = events.makeAsyncIterator()
        let update = try #require(await iterator.next())
        writer.cancel()
        _ = await writer.result
        #expect(update.revision > summary.revision)
        #expect(update.files.map(\.path) == ["README.md"])

        let file = try await client.diffFile(session: session.id, path: "README.md")
        #expect(file.hunks.count == 1)

        try await client.unsubscribe(diff: session.id)
        // The stream ends; an update for one of the last rewrites may still be queued ahead of the end.
        while await iterator.next() != nil {}
    }
}
