import Foundation
@testable import PercolatorClient
@testable import PercolatorCore
import PercolatorProtocol
@testable import PercolatorUIHarnessKit
import Testing

/// `FixtureSpec.child` (#1270): the root session's agent spawns a child through `session.spawn`, named as the spec says,
/// its turn over and unreported (an unfinished child), its changed files left uncommitted in its worktree: archiving
/// the root asks about it, then about its losses (the iOS alert sequence).
@Suite(.timeLimit(.minutes(2))) struct FixtureChildTests {
    @Test func theRootsAgentSpawnsAnUnfinishedChildWithItsChangesLeft() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try FixtureFleetTests.fleet(root: temp.url)
        let spec = FixtureSpec(project: "app", fakeClaudeTurn: .text, child: .init(name: "helper", changedFiles: ["notes.txt"]))
        let info = try await fleet.start(spec)
        // Stopped however the checks end: no daemon outlives the test.
        let checks: Result<Void, any Error>
        do {
            try await Self.check(info, in: fleet)
            checks = .success(())
        } catch {
            checks = .failure(error)
        }
        #expect(await fleet.stop(info.id))
        try checks.get()
    }

    private static func check(_ info: FixtureInfo, in fleet: FixtureFleet) async throws {
        try #require(info.sessions.map(\.name) == ["app", "helper"])
        let daemon = try #require(await fleet.daemon(info.id))
        let (client, welcome) = try await DaemonClient.connect(socketPath: await daemon.socket, clientKind: .test)
        // An early exit leaves it open: the fixture's stop ends its daemon, and the link with it.
        let root = try #require(welcome.snapshot.sessions.first { $0.id.description == info.sessions[0].id })
        let child = try #require(welcome.snapshot.sessions.first { $0.id.description == info.sessions[1].id })
        #expect(child.parentID == root.id)
        #expect(child.name == "helper")
        guard case .worktree(let path, _, _, _) = child.workspace else {
            Issue.record("the child works in a worktree: \(child.workspace)")
            await client.close()
            return
        }
        #expect(FileManager.default.fileExists(atPath: URL(fileURLWithPath: path).appending(path: "notes.txt").path))

        let ask = SessionArchiveParams(sessionID: root.id, removeWorktree: false, force: false, ifIdle: true)
        #expect(try await refusal(client, ask)?.code == .hasChildren)
        var archive = ask
        archive.children = .archive
        let losses = try await refusal(client, archive)
        #expect(losses?.code == .childrenWouldLoseWork)
        #expect(losses?.children?.map(\.name) == ["helper"])
        await client.close()
    }

    static func refusal(_ client: DaemonClient, _ params: SessionArchiveParams) async throws -> ProtocolError? {
        guard case .failure(let error) = try await client.request(.sessionArchive(params)) else { return nil }
        return error
    }
}
