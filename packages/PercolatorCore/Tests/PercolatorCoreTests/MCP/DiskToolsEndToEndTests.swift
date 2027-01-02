import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// The disk tools (#810, ADR 0018) through `DaemonSession` against a real daemon (`ToolConnectionTests` rig): an agent
/// prunes its own checkout's declared matches; another session's id is refused by the daemon.
@Suite(.timeLimit(.minutes(1))) struct DiskToolsEndToEndTests {
    private typealias Rig = ToolConnectionTests.Rig

    private static func session(_ rig: Rig, claiming sessionID: SessionID? = nil) async throws -> DaemonSession {
        let scope = try rig.scope(of: rig.mine)
        let token = await rig.tokens.mint(scope: scope)
        return DaemonSession(socket: rig.socket, token: token, sessionID: sessionID ?? rig.mine.id, agentID: scope.agentID)
    }

    /// The repo ignores `results/` and declares `results/*` disposable, keeping the newest: `results/old` goes, `results/new`
    /// stays.
    private static func declare(_ rig: Rig) async throws -> (old: String, new: String) {
        let repo = rig.f.repo
        try GitFixture.write("results/\n", to: ".gitignore", in: repo)
        try await GitFixture.git(["add", ".gitignore"], in: repo)
        try await GitFixture.git(["commit", "-m", "ignore"], in: repo)
        try GitFixture.write(#"{"disk": {"disposable": [{"glob": "results/*", "keep": 1}]}}"#, to: ".percolator.json", in: repo)
        let root = repo.canonicalized.path
        let old = root + "/results/old", new = root + "/results/new"
        for (folder, age) in [(old, 3600.0), (new, 60.0)] {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 20_000).write(to: URL(fileURLWithPath: folder + "/blob"))
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: folder)
        }
        return (old, new)
    }

    @Test func anAgentSeesAndPrunesItsOwnCheckout() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let paths = try await Self.declare(rig)
        let harness = MCPHarness(context: try await Self.session(rig))

        let usage = await harness.callTool(id: 1, "disk_usage")
        #expect(usage.isError == false, "\(usage.text ?? "")")
        #expect(usage.text?.contains("a disk_prune would delete") == true && usage.text?.contains("\n  results/old") == true, "\(usage.text ?? "")")
        let dry = await harness.callTool(id: 2, "disk_prune", arguments: #"{"dry_run": true}"#)
        #expect(dry.text?.hasPrefix("A prune would delete") == true, "\(dry.text ?? "")")
        #expect(FileManager.default.fileExists(atPath: paths.old))

        let pruned = await harness.callTool(id: 3, "disk_prune")

        #expect(pruned.isError == false)
        #expect(pruned.text?.hasPrefix("Deleted ") == true && pruned.text?.hasSuffix("\n  results/old") == true, "\(pruned.text ?? "")")
        #expect(!FileManager.default.fileExists(atPath: paths.old))
        #expect(FileManager.default.fileExists(atPath: paths.new))
        await harness.finish()
    }

    /// A real prune is never resent: the answer of a second run would say nothing was deleted.
    @Test func aLostPruneIsNotResent() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let paths = try await Self.declare(rig)
        let token = await rig.tokens.mint(scope: try rig.scope(of: rig.mine))
        let faults = BrowserToolsTests.Faults(failures: 1, forwardsFirst: true)
        let session = DaemonSession(sessionID: rig.mine.id) {
            faults.connected()
            let base = try await SocketTransport.connect(unixPath: rig.socket.path)
            return try await DaemonClient.connect(transport: BrowserToolsTests.FaultyTransport(base: base, faults: faults), clientKind: .tool, token: token)
        }
        await #expect {
            _ = try await session.diskPrune(dryRun: false)
        } throws: { error in
            (error as? ToolError)?.message.contains("check with disk_usage before retrying") == true
        }
        #expect(faults.connectionCount == 1)
        #expect(await waitFor { !FileManager.default.fileExists(atPath: paths.old) }, "the first prune reached the daemon")
    }

    @Test func theDaemonRefusesAnotherSessionsCheckout() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let paths = try await Self.declare(rig)
        // A connection scoped to `mine` that names `other`: refused (the daemon's own check: `ToolScopeRoutingTests+Disk`).
        let harness = MCPHarness(context: try await Self.session(rig, claiming: rig.other.id))

        let usage = await harness.callTool(id: 1, "disk_usage")
        let pruned = await harness.callTool(id: 2, "disk_prune")

        #expect(usage.isError == true)
        #expect(pruned.isError == true)
        #expect(FileManager.default.fileExists(atPath: paths.old))
        await harness.finish()
    }

    /// #1734: `project_settings` refuses a rule naming what worktrees copy, takes a broader one and lists what that skips.
    @Test func projectSettingsSaysWhatItsCleanupRulesSkip() async throws {
        let rig = try await ToolConnectionTests.rig()
        defer { Task { await rig.teardown() } }
        let paths = try await Self.declare(rig)
        let harness = MCPHarness(context: try await Self.session(rig))

        let refused = await harness.callTool(
            id: 1, "project_settings",
            arguments: #"{"set": {"worktrees.setup.copy": ["results/old/**"], "disk.disposable": [{"glob": "results/old", "keep": 1}]}}"#)
        #expect(refused.isError == true)
        #expect(refused.text?.contains("which cleanup never deletes") == true, "\(refused.text ?? "")")

        let accepted = await harness.callTool(
            id: 2, "project_settings",
            arguments: #"{"set": {"worktrees.setup.copy": ["results/old/**"], "disk.disposable": [{"glob": "results/*", "keep": 1}]}}"#)
        #expect(accepted.isError == false, "\(accepted.text ?? "")")
        let line = accepted.text?.split(separator: "\n").first { $0.contains("Matched but never deleted") }
        #expect(line?.contains("results/old") == true && line?.contains("results/new") == false, "\(accepted.text ?? "")")

        let pruned = await harness.callTool(id: 3, "disk_prune")
        #expect(pruned.isError == false, "\(pruned.text ?? "")")
        #expect(FileManager.default.fileExists(atPath: paths.old))
        await harness.finish()
    }
}
