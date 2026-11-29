import Foundation
import PercolatorClient
import PercolatorProtocol
import SlotsClient
import Testing
@testable import PercolatorCore

/// Production wiring: a real daemon (its home's xcslot store, ADR 0030) with a temp `HOME` and a fake `xcrun`.
@Suite(.serialized, .timeLimit(.minutes(1))) struct ArchiveCleanupDaemonTests {
    @Test func archivingAnOwnedWorktreeCleansTheSimulatorsOfTheInjectedStore() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let xcslot = paths.xcslotHome
        let log = temp.url.appending(path: "xcrun.log")
        let xcrun = temp.url.appending(path: "fake-xcrun")
        try FakeExecutable.install("#!/bin/sh\necho \"$@\" >> \"${0%/*}/xcrun.log\"\n", at: xcrun) // `log`, beside it
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let path = try StubClaude.path(in: temp.url)
        let home = temp.url.path, xcslotPath = xcslot.path, xcrunPath = xcrun.path
        // Per-session worktrees (#748 pool off): only a removed worktree's simulators are cleaned.
        try paths.createDirectories()
        try #"{"worktrees": {"reuse": false}}"#.write(to: paths.configFile, atomically: true, encoding: .utf8)
        let daemon = try await Daemon(paths: paths, version: "test", environment: {
            CoverageEnvironment.adding(to: ["PATH": path, "HOME": home, "XCSLOT_HOME": xcslotPath, "XCSLOT_XCRUN": xcrunPath])
        }, terminalShell: nil, registry: ProcessGroupRegistry(), xcslotBinary: try FixtureSlotStore.binary())
        try await daemon.start()
        defer { Task { await daemon.stop() } }

        var client = try await EnvelopeClient.connect(to: paths.socket)
        guard case let .project(project) = try await client.request(1, .projectAdd(ProjectAddParams(path: repo.path))),
              case let .sessionCreated(created) = try await client.request(
                2, .sessionCreate(SessionCreateParams(projectID: project.id, name: "wt", workspace: .newWorktree(branch: nil, baseRef: nil)))
              ),
              case let .worktree(worktree, _, _, _) = created.session.workspace else { throw ClientError.unexpectedResponse }

        // The store resolves lazily: nothing exists until the first archive (the home's xcslot folder holds the shims and
        // the import marker, not a store).
        #expect(!FileManager.default.fileExists(atPath: xcslot.appending(path: "v1").path))
        let store = FixtureSlotStore(home: xcslot)
        let canonical = URL(fileURLWithPath: worktree).canonicalized.path
        // Another checkout that still exists: a missing one would be ownerless, and the sweep queued after the archive
        // (#802) would delete its simulator too.
        try store.writeSims([.init(udid: "SIM-IN", worktree: canonical), .init(udid: "SIM-OUT", worktree: repo.canonicalized.path)])

        _ = try await client.request(3, .sessionArchive(SessionArchiveParams(sessionID: created.session.id, removeWorktree: true, force: false)))
        #expect(try await waitFor { try store.simUDIDs() == ["SIM-OUT"] })
        #expect(try String(contentsOf: log, encoding: .utf8).contains("simctl delete SIM-IN"))
    }
}
