import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// One booted device ("B2"), whatever else is asked.
private struct OneBootedSimctl: SimctlRunning {
    func run(_ arguments: [String]) async throws -> Data {
        guard arguments == ["list", "devices", "-j"] else { return Data() }
        let entry = #"{"udid":"B2","name":"phone","state":"Booted","isAvailable":true}"#
        return Data(#"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[\#(entry)]}}"#.utf8)
    }
}

/// An archive through a real daemon (#1330): the session's pins and holds go, and its checkout's private devices nobody
/// else uses are shut down.
@Suite(.timeLimit(.minutes(1))) struct DaemonSimulatorArchiveTests {
    private struct Rig {
        let daemon: Daemon
        let registry: FakeSimRegistry
        let client: DaemonClient
        let project: ProjectID
        let session: SessionID

        func listed() async -> BootedSimulator? {
            let (snapshot, _) = await daemon.slots.subscribe()
            return snapshot.simulators?.first
        }

        /// Registers B2 to the session's checkout.
        func own(name: String = "ptr-a", leased: Bool = false) async throws {
            let state = await daemon.manager.store.snapshot
            let owner = try #require(state.sessions.first { $0.id == session })
            let project = try #require(state.projects.first { $0.id == owner.projectID })
            let checkout = CheckoutEnvironment.checkout(session: owner, project: project).worktree
            registry.update { $0.sims = [FakeSimRegistry.sim("B2", worktree: checkout, name: name, state: "Booted", leased: leased)] }
            await daemon.bootedSimulators.refresh(sample: false)
        }

        func report() async throws {
            _ = try await client.request(.sessionReport(SessionReportParams(sessionID: session, state: .done, summary: "look")))
            #expect(await waitFor { await listed()?.keptBySessionID == session })
        }

        func archive() async throws {
            _ = try await client.request(.sessionArchive(SessionArchiveParams(sessionID: session, removeWorktree: false, force: false)))
        }

        /// Returns once the daemon has let go of whatever was abandoned.
        func settle() async { await daemon.simulatorAbandonment.settled() }

        var shutDown: Bool {
            registry.requests.contains { if case .expire(_, _, let udids) = $0 { udids.contains("B2") } else { false } }
        }
    }

    private func run(_ body: (Rig) async throws -> Void) async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let registry = FakeSimRegistry()
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(),
            xcslotBinary: nil, simctl: OneBootedSimctl(), simWorkerFactory: { _ in StubWorker() },
            simulatorIDValidator: SimulatorProvider.validateLoose, simulatorStatePollInterval: .seconds(3600),
            simulatorRegistry: registry, trackBootedSimulators: true)
        try await daemon.start()
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        do {
            let added = try #require(try await client.addProjectWithRootSession(path: repo.path))
            try await body(Rig(daemon: daemon, registry: registry, client: client, project: added.project.id, session: added.session))
        } catch {
            await client.close()
            await daemon.stop()
            throw error
        }
        await client.close()
        await daemon.stop()
    }

    @Test func anArchiveShutsDownTheDeviceItsReportPinned() async throws {
        try await run { rig in
            try await rig.own()
            try await rig.report()
            try await rig.archive()
            #expect(await waitFor { rig.shutDown })
        }
    }

    @Test func anArchiveEndsTheSessionsOwnHold() async throws {
        try await run { rig in
            try await rig.own()
            _ = try await rig.client.request(.simulatorAttach(SimulatorDeviceParams(sessionID: rig.session, udid: "B2")))
            try await rig.archive()
            #expect(await waitFor { rig.shutDown })
        }
    }

    @Test func anotherSessionInTheCheckoutKeepsTheDeviceUpButTheArchivedPinGoes() async throws {
        try await run { rig in
            _ = try await rig.client.request(.sessionCreate(SessionCreateParams(projectID: rig.project, name: "other", workspace: .root)))
            try await rig.own()
            try await rig.report()
            try await rig.archive()
            #expect(await waitFor { await rig.listed()?.keptUntil == nil })
            await rig.settle()
            #expect(!rig.shutDown)
        }
    }

    /// #1635: the project's workspace shares the folder; only one in use keeps the device up.
    @Test func aWorkspaceInUseKeepsTheDeviceUp() async throws {
        try await run { rig in
            let workspace = try #require(await rig.daemon.manager.store.project(rig.project)?.workspaceSessionID)
            _ = try await rig.client.request(.terminalOpen(TerminalOpenParams(sessionID: workspace, preset: nil, cols: 80, rows: 24)))
            try await rig.own()
            try await rig.archive()
            await rig.settle()
            #expect(!rig.shutDown)
        }
    }

    @Test func removingTheProjectShutsDownTheDeviceItsSessionPinned() async throws {
        try await run { rig in
            try await rig.own()
            try await rig.report()
            _ = try await rig.client.request(.projectRemove(ProjectRemoveParams(projectID: rig.project, removeWorktrees: false, force: true)))
            #expect(await waitFor { rig.shutDown })
        }
    }

    /// The session is already archived and left the device up (a test held it then): removal takes the folder's too.
    @Test func removingTheProjectShutsDownWhatAnArchiveLeftUp() async throws {
        try await run { rig in
            try await rig.own(leased: true)
            try await rig.archive()
            await rig.settle()
            #expect(!rig.shutDown)
            try await rig.own()
            _ = try await rig.client.request(.projectRemove(ProjectRemoveParams(projectID: rig.project, removeWorktrees: false, force: false)))
            #expect(await waitFor { rig.shutDown })
        }
    }

    /// Archived, then unarchived before the release ran: what the session holds now is its own again.
    @Test func aReleaseLeavesASessionThatIsLiveAgainAlone() async throws {
        try await run { rig in
            try await rig.own()
            try await rig.report()
            let state = await rig.daemon.manager.store.snapshot
            let session = try #require(state.sessions.first { $0.id == rig.session })
            let project = try #require(state.projects.first { $0.id == rig.project })
            await rig.daemon.simulatorAbandonment.abandon(AbandonedSimulators(project: project, sessions: [session], projectRemoved: false))
            await rig.settle()
            await rig.daemon.bootedSimulators.refresh(sample: false)
            #expect(await rig.listed()?.keptBySessionID == rig.session)
            #expect(!rig.shutDown)
        }
    }

    @Test func thePersonsPinKeepsTheDeviceUp() async throws {
        try await run { rig in
            try await rig.own()
            _ = try await rig.client.request(.slotsSimulatorKeep(SlotSimulatorKeepParams(udid: "B2", minutes: 60)))
            try await rig.archive()
            await rig.settle()
            #expect(!rig.shutDown)
            #expect(await rig.listed()?.reason == .kept)
        }
    }

    @Test func aLeasedDeviceAndANonPrivateOneStayUp() async throws {
        for (name, leased) in [("ptr-a", true), ("scripted", false)] {
            try await run { rig in
                try await rig.own(name: name, leased: leased)
                try await rig.archive()
                await rig.settle()
                #expect(!rig.shutDown, "\(name) leased: \(leased)")
            }
        }
    }
}
