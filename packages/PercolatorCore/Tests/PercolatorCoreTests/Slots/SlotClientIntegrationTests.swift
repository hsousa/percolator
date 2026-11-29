import Darwin
import Foundation
import PercolatorClient
import PercolatorProtocol
import SlotsClient
import Testing
@testable import PercolatorCore

/// `DaemonClient`'s typed slots API and `SlotQueue` against a real daemon (temp `XCSLOT_HOME`, pid liveness).
@Suite(.serialized, .timeLimit(.minutes(1))) struct SlotClientIntegrationTests {
    @Test(.timeLimit(.minutes(1)))
    func followPushCancelAndPrioritizeThroughTheTypedClient() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let projectURL = temp.url.appending(path: "snout", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: projectURL, withIntermediateDirectories: true)
        let xcslot = paths.xcslotHome
        let path = try StubClaude.path(in: temp.url)
        let home = temp.url.path
        let store = FixtureSlotStore(home: xcslot)
        let variables = store.environment(["PATH": path, "HOME": home])
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: { variables }, terminalShell: nil, registry: ProcessGroupRegistry(), xcslotBinary: try FixtureSlotStore.binary())
        try await daemon.start()
        defer { Task { await daemon.stop() } }
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        guard case let .project(project) = try await client.request(.projectAdd(ProjectAddParams(path: projectURL.path))),
              case let .sessionCreated(created) = try await client.request(
                .sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))
              ) else {
            Issue.record("setup failed"); return
        }

        let (initial, events) = try await client.followSlots()
        #expect(initial.jobs.isEmpty)

        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["30"]
        try sleeper.run()
        defer { if sleeper.isRunning { sleeper.terminate() } }
        try store.enqueue(worktree: projectURL.path, label: "tests", pid: sleeper.processIdentifier, seq: 7)

        var iterator = events.makeAsyncIterator()
        var pushed = try #require(await iterator.next())
        while pushed.jobs.isEmpty { pushed = try #require(await iterator.next()) }
        #expect(pushed.jobs.map(\.id) == ["xcode:7"])
        #expect(pushed.revision > initial.revision)

        try await client.prioritizeSlot(session: created.session.id, minutes: 10)
        #expect(try await store.status().pools.first?.priority?.worktree == projectURL.path)

        try await client.cancelSlot(job: "xcode:7")
        try #require(await slotExited(sleeper), "the cancelled job's process is still running")
        #expect(sleeper.terminationReason == .uncaughtSignal && sleeper.terminationStatus == SIGTERM)
        var latest = pushed
        while !latest.jobs.isEmpty { latest = try #require(await iterator.next()) }
        #expect(latest.jobs.isEmpty)

        await #expect(throws: ProtocolError.self) { try await client.cancelSlot(job: "xcode:7") }
        try await client.unfollowSlots()
        while await iterator.next() != nil {}
    }
}
