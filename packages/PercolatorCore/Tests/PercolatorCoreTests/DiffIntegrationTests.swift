import Foundation
import Testing
import PercolatorProtocol
import PercolatorClient
@testable import PercolatorCore

@Suite(.serialized) struct DiffIntegrationTests {
    @Test(.timeLimit(.minutes(1)))
    func aFileChangedOnDiskIsPushedToASubscribedClient() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let home = temp.url.path
        let daemon = try await Daemon(paths: paths, version: "test", environment: { ["PATH": "/usr/bin:/bin", "HOME": home] })
        try await daemon.start()
        defer { Task { await daemon.stop() } }
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        guard case let .project(project) = try await client.request(.projectAdd(ProjectAddParams(path: repo.path))),
              case let .session(session) = try await client.request(.sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))) else {
            Issue.record("setup failed"); return
        }

        let (summary, events) = try await client.subscribe(diff: session.id)
        #expect(summary.files.isEmpty)
        try await Task.sleep(for: .milliseconds(300)) // the watcher's stream is running
        try GitFixture.write("changed\n", to: "README.md", in: repo)

        var iterator = events.makeAsyncIterator()
        let update = try #require(await iterator.next())
        #expect(update.revision > summary.revision)
        #expect(update.files.map(\.path) == ["README.md"])

        let file = try await client.diffFile(session: session.id, path: "README.md")
        #expect(file.hunks.count == 1)

        try await client.unsubscribe(diff: session.id)
        #expect(await iterator.next() == nil)
    }
}
